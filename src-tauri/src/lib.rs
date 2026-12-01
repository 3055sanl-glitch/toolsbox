//! 供集成测试复用的库入口（生产构建走 main.rs 的 bin）。
//! 暴露建状态、迁移、路由，便于在随机端口起 axum 打全链路。

pub mod almanac;
pub mod auth;
pub mod backup;
pub mod chat;
pub mod db;
pub mod discovery;
pub mod error;
pub mod peer_cache;
pub mod server;
pub mod settings;
pub mod state;
pub mod todo;
pub mod upload;
pub mod watch;
pub mod weather;
pub mod webdav;
pub mod ws;

pub mod test_support {
    use rusqlite::Connection;
    use axum::Router;

    pub fn migrate(conn: &Connection) { crate::db::migrate(conn).unwrap(); }
    pub fn new_state(conn: Connection, device_id: String) -> crate::state::AppState {
        crate::state::AppState::new(conn, device_id, "测试机".into())
    }
    pub fn router(state: crate::state::AppState) -> Router {
        crate::server::router_with_business(state)
    }
}
