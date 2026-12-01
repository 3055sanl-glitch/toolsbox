//! 纯 axum 冒烟服务器（不带 Tauri 窗口）：用于真实进程 curl 验证契约端点。
//! 数据落临时目录，不污染 ~/Workbench。仅开发验证用，不进 dmg。

use rusqlite::Connection;
use workbench::state::AppState;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt().with_max_level(tracing::Level::INFO).init();
    let conn = Connection::open_in_memory()?;
    workbench::db::migrate(&conn)?;
    let state = AppState::new(conn, "smoke-device".into(), "冒烟测试机".into());
    let app = workbench::server::router(state);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:8787").await?;
    println!("SMOKE_SERVER_READY on 127.0.0.1:8787");
    axum::serve(listener, app).await?;
    Ok(())
}
