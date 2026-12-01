//! 局域网自动发现：mDNS/Bonjour 注册 + 浏览，彻底替代二维码配对。
//! 服务类型 `_workbench._tcp.local.`，TXT 携带 device_id/name/version。
//! 借鉴 LanChat / MeshChat / mdns-sd 官方示例（均 Apache-2.0/MIT）。

use std::time::Duration;

use axum::extract::State;
use axum::Json;
use mdns_sd::{IfKind, ServiceDaemon, ServiceEvent, ServiceInfo};
use protocol::{ApiOk, PeersData, Peer};
use tracing::{info, warn};

use crate::state::AppState;

/// mDNS 服务类型（局域网内部使用，非 IANA 注册）。
pub const SERVICE_TYPE: &str = "_workbench._tcp.local.";
/// peer 超过此时间未见广播则视为离线。
const PEER_TTL: Duration = Duration::from_secs(90);

/// 启动 mDNS：注册本机服务 + 浏览同网段设备。
/// 返回 daemon 句柄——调用方必须持有，否则服务随 drop 注销。
pub fn start(device_id: String, name: String, port: u16, version: String, state: AppState) -> anyhow::Result<ServiceDaemon> {
    let daemon = ServiceDaemon::new()?;
    // 只宣告 IPv4，避开 awdl/llw 等 Apple P2P 接口。
    let _ = daemon.disable_interface(IfKind::IPv6);

    let hostname = format!("workbench-{}.local.", device_id);
    let props = [
        ("device_id", device_id.as_str()),
        ("name", name.as_str()),
        ("version", version.as_str()),
    ];
    let info = ServiceInfo::new(SERVICE_TYPE, &device_id, &hostname, "", port, &props[..])?
        .enable_addr_auto();
    daemon.register(info)?;
    info!(%device_id, %name, %port, "mDNS service registered");

    let rx = daemon.browse(SERVICE_TYPE)?;
    let self_id = device_id.clone();
    let state_bg = state.clone();
    std::thread::spawn(move || {
        while let Ok(event) = rx.recv() {
            match event {
                ServiceEvent::ServiceResolved(info) => {
                    let props = &info.txt_properties;
                    let pid = props.get("device_id").map(|p| p.val_str()).unwrap_or("").to_string();
                    if pid.is_empty() || pid == self_id { continue; }
                    let pname = props.get("name").map(|p| p.val_str()).unwrap_or(&pid).to_string();
                    let pver = props.get("version").map(|p| p.val_str()).unwrap_or("").to_string();

                    let addrs = info.get_addresses_v4();
                    let ip = addrs.iter()
                        .find(|a| !a.is_loopback() && !a.is_link_local())
                        .or_else(|| addrs.iter().find(|a| !a.is_loopback()))
                        .map(|a| a.to_string());
                    let Some(ip) = ip else { continue; };

                    let peer = Peer {
                        device_id: pid.clone(), name: pname, ip,
                        port: info.port, version: pver, is_self: false,
                    };
                    let is_new = crate::peer_cache::upsert(peer.clone());
                    cache_peer(&state_bg, &peer);
                    if is_new {
                        info!(device_id = %pid, ip = %peer.ip, "peer online");
                        state_bg.broadcast(protocol::ServerFrame::PeerOnline { v: 1, peer });
                    } else {
                        crate::peer_cache::touch(&pid);
                    }
                }
                ServiceEvent::ServiceRemoved(_, fullname) => {
                    let pid = fullname.split('.').next().unwrap_or("").to_string();
                    if pid.is_empty() { continue; }
                    if let Some(peer) = crate::peer_cache::remove(&pid) {
                        info!(device_id = %pid, name = %peer.name, "peer offline");
                        state_bg.broadcast(protocol::ServerFrame::PeerOffline { v: 1, device_id: pid });
                    }
                }
                other => { let _ = other; }
            }
        }
        warn!("mDNS browse loop exited");
    });

    let state_ttl = state.clone();
    std::thread::spawn(move || loop {
        std::thread::sleep(Duration::from_secs(30));
        for pid in crate::peer_cache::prune(PEER_TTL) {
            state_ttl.broadcast(protocol::ServerFrame::PeerOffline { v: 1, device_id: pid });
        }
    });

    Ok(daemon)
}

/// 把发现过的 peer 落到 settings 表旁的 peers 表，供下次启动显示"最近设备"。
fn cache_peer(state: &AppState, peer: &Peer) {
    let conn = state.db();
    let now = chrono::Utc::now().to_rfc3339();
    if let Err(e) = conn.execute(
        "INSERT INTO peers(device_id,name,ip,port,version,last_seen) VALUES(?1,?2,?3,?4,?5,?6)
         ON CONFLICT(device_id) DO UPDATE SET name=excluded.name, ip=excluded.ip,
           port=excluded.port, version=excluded.version, last_seen=excluded.last_seen",
        rusqlite::params![peer.device_id, peer.name, peer.ip, peer.port, peer.version, now],
    ) {
        warn!(error = %e, "cache peer failed");
    }
}

/// GET /api/peers —— 当前在线设备 + 自身 device_id。
pub async fn list_peers(State(state): State<AppState>) -> Json<ApiOk<PeersData>> {
    let mut peers = crate::peer_cache::snapshot();
    // 把本机也放进列表，前端用它渲染"我"的头像与私聊入口。
    peers.insert(0, Peer {
        device_id: state.device_id(),
        name: state.device_name(),
        ip: state.lan_ip().unwrap_or_default(),
        port: protocol::DEFAULT_PORT,
        version: env!("CARGO_PKG_VERSION").to_string(),
        is_self: true,
    });
    Json(ApiOk::new(PeersData { peers, self_device_id: state.device_id() }))
}
