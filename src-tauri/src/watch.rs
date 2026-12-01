//! 一起看：局域网 / 自建服务器上的「视频房间」。
//!
//! 设计目标很小：几个设备进同一个房间，看同一个视频地址，播放/暂停/拖进度
//! 由任意一台发起、其余跟随。视频本身不经过服务端转发（各端自己拉流），
//! 服务端只做「房间状态 + 事件广播」，所以带宽开销可以忽略。
//!
//! - 房间是内存态的，最后一个成员离开即销毁；
//! - 房间码 6 位（去掉 0/O/1/I 之类易混字符），局域网内口头报一下就能进；
//! - 协议是纯 JSON 帧，字段全部可选，老客户端遇到不认识的 type 直接忽略。

use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{Path, Query};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use crate::state::AppState;
use axum::{Json, Router};
use futures::StreamExt;
use serde::Deserialize;
use serde_json::{json, Value};
use tokio::sync::broadcast;
use tracing::info;

const CODE_ALPHABET: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
/// 房间上限：局域网场景，几个人到十几个人足够；上限也能挡住误用。
const MAX_USERS: usize = 16;
/// 单个房间保留的最近消息条数。
const MAX_CHAT: usize = 60;

#[derive(Clone)]
struct RoomState {
    video: String,
    title: String,
    playing: bool,
    /// 最后一次事件发生时的播放位置（秒）。
    position: f64,
    /// 事件发生的服务端毫秒时间戳，跟随端用它换算「现在应该播到哪」。
    at: i64,
    users: Vec<(String, String)>,
    chat: Vec<Value>,
    /// 房间倍速。倍速会影响「经过这段时间该播多远」，所以必须全房间一致，
    /// 由任意一端修改后广播，跟随端按 position + 经过时间 × speed 外推。
    speed: f64,
}

impl Default for RoomState {
    fn default() -> Self {
        Self {
            video: String::new(),
            title: String::new(),
            playing: false,
            position: 0.0,
            at: 0,
            users: Vec::new(),
            chat: Vec::new(),
            speed: 1.0,
        }
    }
}

struct Room {
    code: String,
    state: Mutex<RoomState>,
    tx: broadcast::Sender<String>,
}

impl Room {
    fn new(code: String) -> Self {
        let (tx, _) = broadcast::channel(64);
        Self { code, state: Mutex::new(RoomState::default()), tx }
    }

    fn snapshot(&self) -> Value {
        let s = self.state.lock().unwrap();
        json!({
            "type": "state",
            "code": self.code,
            "video": s.video,
            "title": s.title,
            "playing": s.playing,
            "position": s.position,
            "speed": s.speed,
            "at": s.at,
            "now": now_ms(),
            "users": s.users.iter().map(|(_, n)| n.clone()).collect::<Vec<_>>(),
            "chat": s.chat,
        })
    }

    fn users_frame(&self) -> Value {
        let s = self.state.lock().unwrap();
        json!({
            "type": "users",
            "users": s.users.iter().map(|(_, n)| n.clone()).collect::<Vec<_>>(),
        })
    }
}

fn hub() -> &'static Mutex<HashMap<String, Arc<Room>>> {
    static HUB: OnceLock<Mutex<HashMap<String, Arc<Room>>>> = OnceLock::new();
    HUB.get_or_init(|| Mutex::new(HashMap::new()))
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn new_code() -> String {
    use rand::Rng;
    let mut rng = rand::thread_rng();
    (0..6)
        .map(|_| CODE_ALPHABET[rng.gen_range(0..CODE_ALPHABET.len())] as char)
        .collect()
}

fn room_for(code: &str) -> Arc<Room> {
    let code = code.trim().to_uppercase();
    let mut map = hub().lock().unwrap();
    if let Some(r) = map.get(&code) {
        return r.clone();
    }
    let room = Arc::new(Room::new(code.clone()));
    map.insert(code, room.clone());
    room
}

// MARK: - REST

#[derive(Deserialize)]
pub struct CreateReq {
    #[serde(default)]
    name: String,
}

/// POST /api/watch/create —— 开一个新房间，返回 6 位房间码。
pub async fn create_room(Json(req): Json<CreateReq>) -> Json<Value> {
    let code = {
        let mut map = hub().lock().unwrap();
        let mut candidate = new_code();
        let mut guard = 0;
        while map.contains_key(&candidate) && guard < 32 {
            candidate = new_code();
            guard += 1;
        }
        map.insert(candidate.clone(), Arc::new(Room::new(candidate.clone())));
        candidate
    };
    info!(room = %code, host = %req.name, "watch room created");
    Json(json!({ "ok": true, "data": { "code": code } }))
}

/// GET /api/watch/room/{code} —— 房间是否还存在（加入前的连通性检查）。
pub async fn room_info(Path(code): Path<String>) -> Response {
    let code = code.trim().to_uppercase();
    let room = hub().lock().unwrap().get(&code).cloned();
    match room {
        Some(room) => Json(json!({ "ok": true, "data": room.snapshot() })).into_response(),
        None => (
            axum::http::StatusCode::NOT_FOUND,
            Json(json!({ "ok": false, "error": { "code": "ROOM_NOT_FOUND", "message": "房间不存在或已关闭" } })),
        )
            .into_response(),
    }
}

// MARK: - WebSocket

#[derive(Deserialize)]
pub struct WsQuery {
    room: String,
    #[serde(default)]
    name: String,
}

/// GET /api/watch/ws?room=CODE&name=名字
pub async fn ws_upgrade(Query(q): Query<WsQuery>, upgrade: WebSocketUpgrade) -> Response {
    upgrade.on_upgrade(move |ws| handle(ws, q))
}

async fn handle(mut ws: WebSocket, q: WsQuery) {
    let room = room_for(&q.room);
    let name = if q.name.trim().is_empty() { "未命名设备".to_string() } else { q.name.trim().to_string() };
    let uid = uuid::Uuid::new_v4().simple().to_string();
    let mut rx = room.tx.subscribe();

    let full = {
        let mut st = room.state.lock().unwrap();
        if st.users.len() >= MAX_USERS {
            true
        } else {
            st.users.push((uid.clone(), name.clone()));
            false
        }
    };
    if full {
        let busy = json!({ "type": "error", "message": "房间已满（最多 16 台设备）" }).to_string();
        let _ = ws.send(Message::Text(busy.into())).await;
        return;
    }

    // 先回一份完整状态，随后把「有人进来」告诉所有人。
    let hello = room.snapshot().to_string();
    if ws.send(Message::Text(hello.into())).await.is_err() {
        remove_user(&room, &uid);
        return;
    }
    let _ = room.tx.send(room.users_frame().to_string());

    let mut heartbeat = tokio::time::interval(std::time::Duration::from_secs(20));
    heartbeat.tick().await;

    loop {
        tokio::select! {
            _ = heartbeat.tick() => {
                if ws.send(Message::Ping(Vec::new().into())).await.is_err() { break; }
            }
            incoming = ws.next() => {
                let Some(Ok(msg)) = incoming else { break };
                match msg {
                    Message::Text(text) => {
                        if let Ok(v) = serde_json::from_str::<Value>(&text) {
                            handle_client_frame(&room, &uid, &name, v);
                        }
                    }
                    Message::Close(_) => break,
                    _ => {}
                }
            }
            broadcasted = rx.recv() => {
                match broadcasted {
                    Ok(payload) => {
                        if ws.send(Message::Text(payload.into())).await.is_err() { break; }
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => {
                        // 掉队了就直接补一份最新状态，比逐条补更省事。
                        if ws.send(Message::Text(room.snapshot().to_string().into())).await.is_err() { break; }
                    }
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
        }
    }

    remove_user(&room, &uid);
    info!(room = %room.code, user = %name, "watch client left");
}

fn handle_client_frame(room: &Arc<Room>, uid: &str, name: &str, v: Value) {
    let kind = v.get("type").and_then(|x| x.as_str()).unwrap_or("");
    match kind {
        "play" | "pause" | "seek" | "video" | "speed" => {
            let mut st = room.state.lock().unwrap();
            match kind {
                "play" => st.playing = true,
                "pause" => st.playing = false,
                "speed" => {
                    if let Some(sp) = v.get("speed").and_then(|x| x.as_f64()) {
                        if sp.is_finite() {
                            st.speed = sp.clamp(0.25, 3.0);
                        }
                    }
                }
                "video" => {
                    st.video = v.get("url").and_then(|x| x.as_str()).unwrap_or("").to_string();
                    st.title = v.get("title").and_then(|x| x.as_str()).unwrap_or("").to_string();
                    st.position = 0.0;
                    st.playing = false;
                }
                _ => {}
            }
            if let Some(t) = v.get("t").and_then(|x| x.as_f64()) {
                if t.is_finite() {
                    st.position = t.clamp(0.0, 86_400.0);
                }
            }
            st.at = now_ms();
            let at = st.at;
            let pos = st.position;
            let playing = st.playing;
            let speed = st.speed;
            let video = st.video.clone();
            let title = st.title.clone();
            drop(st);
            let frame = json!({
                "type": "sync",
                "action": kind,
                "from": name,
                "fromId": uid,
                "video": video,
                "title": title,
                "playing": playing,
                "position": pos,
                "speed": speed,
                "at": at,
                "now": now_ms(),
            });
            let _ = room.tx.send(frame.to_string());
        }
        "chat" => {
            let text = v.get("text").and_then(|x| x.as_str()).unwrap_or("").trim().to_string();
            let text: String = text.chars().take(300).collect();
            if text.is_empty() {
                return;
            }
            let frame = json!({ "type": "chat", "from": name, "text": text, "at": now_ms() });
            {
                let mut st = room.state.lock().unwrap();
                st.chat.push(frame.clone());
                if st.chat.len() > MAX_CHAT {
                    let drop_n = st.chat.len() - MAX_CHAT;
                    st.chat.drain(0..drop_n);
                }
            }
            let _ = room.tx.send(frame.to_string());
        }
        "ping" => {
            let _ = room.tx.send(json!({ "type": "pong" }).to_string());
        }
        _ => {}
    }
}

fn remove_user(room: &Arc<Room>, uid: &str) {
    {
        let mut st = room.state.lock().unwrap();
        st.users.retain(|(id, _)| id != uid);
    }
    let empty = room.state.lock().unwrap().users.is_empty();
    if empty {
        // 最后一个人走了：房间连同聊天记录一起回收。
        hub().lock().unwrap().remove(&room.code);
        info!(room = %room.code, "watch room closed");
    } else {
        let _ = room.tx.send(room.users_frame().to_string());
    }
}

// MARK: - 路由

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/api/watch/create", post(create_room))
        .route("/api/watch/room/{code}", get(room_info))
        .route("/api/watch/ws", get(ws_upgrade))
}
