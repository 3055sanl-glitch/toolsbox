//! 集成测试：随机端口起 axum，打全链路 HTTP 请求（真实 TCP，非 oneshot）。
//! 覆盖局域网自动信任、设备发现、私聊会话、消息幂等、上传断点。

use std::net::SocketAddr;

use reqwest::Client;
use rusqlite::Connection;
use serde_json::{json, Value};
use tokio::net::TcpListener;

struct TestServer { addr: SocketAddr, client: Client }

async fn spawn() -> TestServer {
    let conn = Connection::open_in_memory().unwrap();
    workbench::test_support::migrate(&conn);
    let state = workbench::test_support::new_state(conn, "device-A".into());
    let app = workbench::test_support::router(state);
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap(); });
    TestServer { addr, client: Client::new() }
}

impl TestServer {
    fn url(&self, path: &str) -> String { format!("http://{}{}", self.addr, path) }
    async fn get(&self, path: &str) -> reqwest::Response {
        self.client.get(self.url(path)).send().await.unwrap()
    }
    async fn json(&self, method: reqwest::Method, path: &str, body: Value) -> reqwest::Response {
        self.client.request(method, self.url(path)).json(&body).send().await.unwrap()
    }
}

#[tokio::test]
async fn full_chain_smoke() {
    let s = spawn().await;

    // health 纯 JSON
    let r = s.get("/health").await;
    assert_eq!(r.status(), 200);
    let j: Value = r.json().await.unwrap();
    assert_eq!(j["ok"], true);
    // 版本号跟着 Cargo.toml 走，不要在这里写死——写死会随每次发版静默失效。
    assert_eq!(j["data"]["version"], env!("CARGO_PKG_VERSION"));

    // 自动信任：无 token 直接访问待办
    let r = s.get("/api/todos").await;
    assert_eq!(r.status(), 200);

    // /api/peers 含自身
    let r = s.get("/api/peers").await;
    assert_eq!(r.status(), 200);
    let j: Value = r.json().await.unwrap();
    assert_eq!(j["data"]["self_device_id"], "device-A");
    assert_eq!(j["data"]["peers"][0]["is_self"], true);

    // 待办 CRUD
    let r = s.json(reqwest::Method::POST, "/api/todos", json!({"title":"集成测试待办","due":null,"sort":1})).await;
    assert_eq!(r.status(), 200);
    let j: Value = r.json().await.unwrap();
    let id = j["data"]["id"].as_str().unwrap().to_string();
    let updated = j["data"]["updated_at"].as_str().unwrap().to_string();

    let r = s.get("/api/todos").await;
    let j: Value = r.json().await.unwrap();
    assert_eq!(j["data"].as_array().unwrap().len(), 1);

    // 乐观锁 409 + current
    let r = s.json(reqwest::Method::PATCH, &format!("/api/todos/{}", id),
        json!({"done":true,"updated_at":"2000-01-01T00:00:00Z"})).await;
    assert_eq!(r.status(), 409);
    let j: Value = r.json().await.unwrap();
    assert_eq!(j["error"]["code"], "TODO_CONFLICT");
    assert!(j["error"]["current"].is_object());

    let r = s.json(reqwest::Method::PATCH, &format!("/api/todos/{}", id),
        json!({"done":true,"updated_at":updated})).await;
    assert_eq!(r.status(), 200);

    // 同 id 群消息两次 -> seq 相同（幂等）
    let msg = json!({"id":"idem-1","client_id":"c1","sender":"测试","body":"你好","created_at":"2026-11-27T10:00:00+08:00","conversation_id":"group:lan"});
    let r = s.json(reqwest::Method::POST, "/api/messages", msg.clone()).await;
    let seq1: i64 = r.json::<Value>().await.unwrap()["data"]["seq"].as_i64().unwrap();
    let r = s.json(reqwest::Method::POST, "/api/messages", msg).await;
    let seq2: i64 = r.json::<Value>().await.unwrap()["data"]["seq"].as_i64().unwrap();
    assert_eq!(seq1, seq2, "same id must be idempotent");

    // 私聊消息 -> 独立会话，不串到群
    let dm = json!({"id":"dm-1","client_id":"c1","sender":"测试","body":"私聊内容","created_at":"2026-11-27T10:01:00+08:00","conversation_id":"d:device-B","to_device":"device-B"});
    let r = s.json(reqwest::Method::POST, "/api/messages", dm).await;
    assert_eq!(r.status(), 200);

    let r = s.get("/api/messages?conversation_id=group:lan&after_seq=0&limit=200").await;
    let j: Value = r.json().await.unwrap();
    assert_eq!(j["data"]["messages"].as_array().unwrap().len(), 1, "群会话不应含私聊");

    let r = s.get("/api/messages?conversation_id=d:device-B&after_seq=0&limit=200").await;
    let j: Value = r.json().await.unwrap();
    assert_eq!(j["data"]["messages"].as_array().unwrap().len(), 1, "私聊会话独立");

    // 会话列表
    let r = s.get("/api/conversations").await;
    let j: Value = r.json().await.unwrap();
    assert!(j["data"]["conversations"].as_array().unwrap().len() >= 2);

    println!("SMOKE OK: health/peers/todo/group+dm messages/conversations all green");
}

/// T-05/T-06: 上传 offset 权威、断点续传、篡改块拒收（自动信任，无 token）。
#[tokio::test]
async fn upload_resume_and_offset_guard() {
    let s = spawn().await;
    let full = "hello world";
    use sha2::{Digest, Sha256};
    let full_hash = hex::encode(Sha256::digest(full.as_bytes()));

    let init = s.json(reqwest::Method::POST, "/api/uploads/init",
        json!({"filename":"resume.txt","size":full.len(),"chunk_size":5,"sha256_full":full_hash})).await;
    let j: Value = init.json().await.unwrap();
    let uid = j["data"]["upload_id"].as_str().unwrap().to_string();

    let h1 = hex::encode(Sha256::digest(b"hello"));
    let r = s.client.patch(s.url(&format!("/api/uploads/{}/chunk", uid)))
        .header("Upload-Offset", "0")
        .header("Upload-Length", "11")
        .header("X-Chunk-SHA256", &h1)
        .body("hello".to_string()).send().await.unwrap();
    assert_eq!(r.status(), 200);
    let j: Value = r.json().await.unwrap();
    assert_eq!(j["data"]["offset"], 5);

    // 错误 offset -> 409 + 服务端权威 offset
    let r = s.client.patch(s.url(&format!("/api/uploads/{}/chunk", uid)))
        .header("Upload-Offset", "0")
        .header("Upload-Length", "11")
        .header("X-Chunk-SHA256", &h1)
        .body("hello".to_string()).send().await.unwrap();
    assert_eq!(r.status(), 409);
    let j: Value = r.json().await.unwrap();
    assert_eq!(j["error"]["code"], "UPLOAD_OFFSET_MISMATCH");
    assert_eq!(j["error"]["offset"], 5);

    // 篡改 hash -> 422
    let r = s.client.patch(s.url(&format!("/api/uploads/{}/chunk", uid)))
        .header("Upload-Offset", "5")
        .header("Upload-Length", "11")
        .header("X-Chunk-SHA256", "deadbeef")
        .body(" world".to_string()).send().await.unwrap();
    assert_eq!(r.status(), 422);
    let j: Value = r.json().await.unwrap();
    assert_eq!(j["error"]["code"], "UPLOAD_HASH_MISMATCH");

    let h2 = hex::encode(Sha256::digest(b" world"));
    let r = s.client.patch(s.url(&format!("/api/uploads/{}/chunk", uid)))
        .header("Upload-Offset", "5")
        .header("Upload-Length", "11")
        .header("X-Chunk-SHA256", &h2)
        .body(" world".to_string()).send().await.unwrap();
    assert_eq!(r.status(), 200);

    let r = s.json(reqwest::Method::POST, &format!("/api/uploads/{}/complete", uid),
        json!({"sha256_full":full_hash})).await;
    assert_eq!(r.status(), 200, "complete body: {:?}", r.text().await.ok());
    println!("UPLOAD RESUME OK: offset guard 409, hash guard 422, resume complete");
}
