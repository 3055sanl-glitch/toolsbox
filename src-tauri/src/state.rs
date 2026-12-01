//! AppState：HTTP 服务、SQLite、Web 窗口共享的单一状态。
//!
//! 信任模型（v0.6.17 起）：**回环免验，局域网需令牌**。
//! 本机 App 只走 127.0.0.1，因此它的所有请求都不需要令牌；
//! 同一 Wi-Fi 下的其他设备访问敏感接口（聊天记录、文件、设置、待办）
//! 必须带 `X-Workbench-Token`，令牌首次启动生成并落在 settings 表。
//! 跨设备协作需要的两个入口（消息转发 /api/relay、一起看 /api/watch/*）
//! 保持免验——它们靠 capability（目标设备 / 房间码）而不是身份。

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use rand::RngCore;
use rusqlite::Connection;
use tokio::sync::broadcast;

use protocol::ServerFrame;

/// 应用全局状态。克隆是廉价的（内部全 Arc）。
#[derive(Clone)]
pub struct AppState {
    inner: Arc<Inner>,
}

struct Inner {
    pub db: Mutex<Connection>,
    /// 本机持久设备 ID（首次启动生成，落 settings 表）。
    pub device_id: String,
    /// 本机显示名（默认"我的 Mac"，可改）。
    pub device_name: String,
    /// 本机局域网 IP（mDNS 注册后赋值）。
    pub lan_ip: Mutex<String>,
    /// 局域网访问令牌：跨设备读敏感数据时校验；本机回环不校验。
    pub lan_token: String,
    /// WS 广播通道：所有客户端共享。
    pub broadcast: broadcast::Sender<ServerFrame>,
    started_at: Instant,
    pub backup_busy: AtomicU64,
    pub last_backup_ts: AtomicU64,
}

impl AppState {
    pub fn new(conn: Connection, device_id: String, device_name: String) -> Self {
        let (tx, _) = broadcast::channel(256);
        let lan_token = Self::load_or_create_lan_token(&conn);
        Self {
            inner: Arc::new(Inner {
                db: Mutex::new(conn),
                device_id,
                device_name,
                lan_ip: Mutex::new(String::new()),
                lan_token,
                broadcast: tx,
                started_at: Instant::now(),
                backup_busy: AtomicU64::new(0),
                last_backup_ts: AtomicU64::new(0),
            }),
        }
    }

    /// 局域网令牌：读已有的；没有（或明显损坏）就生成 48 位 hex 并落库。
    /// settings 表在测试里可能还没建，失败就退化成内存令牌，不 panic。
    fn load_or_create_lan_token(conn: &Connection) -> String {
        if let Ok(v) = conn.query_row(
            "SELECT value FROM settings WHERE key='lan_token'",
            [],
            |r| r.get::<_, String>(0),
        ) {
            if v.len() >= 32 {
                return v;
            }
        }
        let mut bytes = [0u8; 24];
        rand::thread_rng().fill_bytes(&mut bytes);
        let token = hex::encode(bytes);
        let _ = conn.execute(
            "INSERT INTO settings(key,value) VALUES('lan_token',?1)
             ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            rusqlite::params![token],
        );
        token
    }

    pub fn lan_token(&self) -> String { self.inner.lan_token.clone() }

    /// 常数时间比较，避免按字节提前返回泄露前缀。
    pub fn token_matches(&self, candidate: &str) -> bool {
        let a = self.inner.lan_token.as_bytes();
        let b = candidate.as_bytes();
        if a.len() != b.len() { return false; }
        let mut diff = 0u8;
        for i in 0..a.len() { diff |= a[i] ^ b[i]; }
        diff == 0
    }

    /// 生成 16 字节随机设备 ID（hex，URL-safe 且适合做 mDNS instance name）。
    pub fn generate_device_id() -> String {
        let mut bytes = [0u8; 16];
        rand::thread_rng().fill_bytes(&mut bytes);
        hex::encode(bytes)
    }

    pub fn device_id(&self) -> String { self.inner.device_id.clone() }
    pub fn device_name(&self) -> String { self.inner.device_name.clone() }

    pub fn set_lan_ip(&self, ip: String) {
        *self.inner.lan_ip.lock().unwrap() = ip;
    }
    pub fn lan_ip(&self) -> Option<String> {
        let s = self.inner.lan_ip.lock().unwrap().clone();
        if s.is_empty() { None } else { Some(s) }
    }

    pub fn uptime_s(&self) -> u64 { self.inner.started_at.elapsed().as_secs() }

    pub fn subscribe(&self) -> broadcast::Receiver<ServerFrame> { self.inner.broadcast.subscribe() }

    pub fn broadcast(&self, frame: ServerFrame) { let _ = self.inner.broadcast.send(frame.versioned()); }

    pub fn db(&self) -> std::sync::MutexGuard<'_, Connection> {
        self.inner.db.lock().expect("db lock poisoned")
    }

    pub fn try_lock_backup(&self) -> bool {
        self.inner.backup_busy.compare_exchange(0, 1, Ordering::SeqCst, Ordering::SeqCst).is_ok()
    }
    pub fn unlock_backup(&self) { self.inner.backup_busy.store(0, Ordering::SeqCst); }
    pub fn set_last_backup_ts(&self, ts: u64) { self.inner.last_backup_ts.store(ts, Ordering::SeqCst); }
    pub fn last_backup_ts(&self) -> u64 { self.inner.last_backup_ts.load(Ordering::SeqCst) }
}
