//! 无界面后端守护进程（由 Swift App 自动拉起）。
//!
//! 与 main.rs 的 bootstrap 逻辑完全一致：DB 迁移、持久 device_id/name、
//! 探测 LAN IP、注册 mDNS `_workbench._tcp.local.`、启动 axum 监听。
//! 区别仅在于：不创建 Tauri 窗口，纯后台运行，stdout 打印一行 READY 供父进程确认。

use std::path::PathBuf;

use tracing::{error, info};
use workbench::{db, discovery, server, state::AppState};

fn init_logging(home: &std::path::Path) {
    let logs = home.join("logs");
    let _ = std::fs::create_dir_all(&logs);
    if let Ok(file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(logs.join("workbench.log"))
    {
        let subscriber = tracing_subscriber::fmt()
            .with_max_level(tracing::Level::INFO)
            .with_target(true)
            .json()
            .with_writer(std::sync::Mutex::new(file))
            .finish();
        tracing::subscriber::set_global_default(subscriber).ok();
    } else {
        let subscriber = tracing_subscriber::fmt()
            .with_max_level(tracing::Level::INFO)
            .json()
            .finish();
        tracing::subscriber::set_global_default(subscriber).ok();
    }
}

fn hostname_or_default() -> String {
    std::process::Command::new("scutil")
        .args(["--get", "LocalHostName"])
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "我的 Mac".to_string())
}

fn bootstrap() -> anyhow::Result<(AppState, PathBuf)> {
    db::ensure_dirs()?;
    let home = db::workbench_home()?;
    init_logging(&home);

    // 首次启动把 bundle 内的黄历数据复制到 ~/Workbench/almanac。
    if let Err(e) = workbench::almanac::ensure_almanac() {
        error!(error = %e, "almanac bootstrap skipped");
    }

    let db_file = db::db_path()?;
    let conn = db::open(&db_file)?;
    db::migrate(&conn)?;

    let get_setting = |key: &str| -> Option<String> {
        conn.query_row(
            "SELECT value FROM settings WHERE key=?1",
            rusqlite::params![key],
            |r| r.get(0),
        )
        .ok()
    };
    let set_setting = |key: &str, val: &str| -> anyhow::Result<()> {
        conn.execute(
            "INSERT INTO settings(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            rusqlite::params![key, val],
        )?;
        Ok(())
    };
    let device_id = match get_setting("device_id") {
        Some(v) if !v.is_empty() => v,
        _ => {
            let v = AppState::generate_device_id();
            set_setting("device_id", &v)?;
            v
        }
    };
    let device_name = match get_setting("device_name") {
        Some(v) if !v.is_empty() => v,
        _ => {
            let v = hostname_or_default();
            set_setting("device_name", &v)?;
            v
        }
    };
    info!(%device_id, %device_name, "device identity ready (headless)");
    Ok((AppState::new(conn, device_id, device_name), home))
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let (state, _home) = match bootstrap() {
        Ok(v) => v,
        Err(e) => {
            eprintln!("bootstrap failed: {e:#}");
            std::process::exit(1);
        }
    };

    if let Some(ip) = server::detect_lan_ip() {
        state.set_lan_ip(ip.to_string());
    }

    let device_id = state.device_id();
    let device_name = state.device_name();
    // 默认 8787；`WORKBENCH_PORT` 只用于本地联调/验收（起第二个实例不占正式端口）。
    let port = std::env::var("WORKBENCH_PORT")
        .ok()
        .and_then(|v| v.parse::<u16>().ok())
        .unwrap_or(protocol::DEFAULT_PORT);
    let version = env!("CARGO_PKG_VERSION").to_string();

    // 持有 daemon 句柄直到进程退出——drop 即注销 mDNS 服务。
    let _mdns = match discovery::start(
        device_id.clone(),
        device_name.clone(),
        port,
        version.clone(),
        state.clone(),
    ) {
        Ok(d) => {
            info!("mDNS registered");
            Some(d)
        }
        Err(e) => {
            error!(error = %e, "mDNS start failed; LAN discovery disabled");
            None
        }
    };

    // 父进程（Swift）读取这一行确认就绪；JSON 便于将来扩展。
    println!(
        "WORKBENCH_SERVER_READY {{\"device_id\":\"{}\",\"name\":\"{}\",\"port\":{},\"version\":\"{}\"}}",
        device_id, device_name, port, version
    );

    if let Err(e) = server::serve(state, port).await {
        error!(error = %e, "axum server exited");
        return Err(e);
    }
    Ok(())
}
