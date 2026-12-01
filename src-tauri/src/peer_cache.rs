//! 进程内在线设备缓存（mDNS 浏览结果）。全局单例，无需外部依赖。

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::Instant;

use protocol::Peer;

pub struct Entry {
    pub peer: Peer,
    pub seen: Instant,
}

pub struct PeerCache {
    map: Mutex<HashMap<String, Entry>>,
}

static CACHE: OnceLock<PeerCache> = OnceLock::new();

fn cache() -> &'static PeerCache {
    CACHE.get_or_init(|| PeerCache { map: Mutex::new(HashMap::new()) })
}

/// 插入或刷新一个 peer，返回 true 表示是新发现的。
pub fn upsert(peer: Peer) -> bool {
    let mut m = cache().map.lock().unwrap();
    let is_new = !m.contains_key(&peer.device_id);
    m.insert(peer.device_id.clone(), Entry { peer, seen: Instant::now() });
    is_new
}

/// 移除 peer，返回被移除的 peer（若存在）。
pub fn remove(device_id: &str) -> Option<Peer> {
    let mut m = cache().map.lock().unwrap();
    m.remove(device_id).map(|e| e.peer)
}

/// 刷新 TTL：收到 mDNS 响应时调用（同名服务重复广播）。
pub fn touch(device_id: &str) {
    if let Some(e) = cache().map.lock().unwrap().get_mut(device_id) {
        e.seen = Instant::now();
    }
}

/// 当前快照（按名字排序，前端稳定渲染）。
pub fn snapshot() -> Vec<Peer> {
    let mut out: Vec<Peer> = cache().map.lock().unwrap().values().map(|e| e.peer.clone()).collect();
    out.sort_by(|a, b| a.name.cmp(&b.name).then(a.device_id.cmp(&b.device_id)));
    out
}

/// 清理超过 ttl 未刷新的 peer，返回被清理的 device_id 列表。
pub fn prune(ttl: std::time::Duration) -> Vec<String> {
    let now = Instant::now();
    let mut m = cache().map.lock().unwrap();
    let stale: Vec<String> = m.iter()
        .filter(|(_, e)| now.duration_since(e.seen) > ttl)
        .map(|(k, _)| k.clone()).collect();
    for id in &stale { m.remove(id); }
    stale
}
