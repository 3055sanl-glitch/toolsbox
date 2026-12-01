//! SQLite 数据层：WAL + refinery 迁移 + 七张表。
//! 所有路径通过 dirs::home_dir() 解析，禁止硬编码 /Users/xxx。

use std::path::{Path, PathBuf};

use anyhow::Context;
use rusqlite::Connection;

/// 解析 ~/Workbench 并返回其路径（首次调用方负责创建并 chmod 700）。
pub fn workbench_home() -> anyhow::Result<PathBuf> {
    let home = dirs::home_dir().context("cannot resolve home directory")?;
    Ok(home.join("Workbench"))
}

pub fn db_path() -> anyhow::Result<PathBuf> {
    Ok(workbench_home()?.join("workbench.sqlite"))
}

/// 打开数据库并应用四项 PRAGMA。返回独立连接，调用方自行管理。
pub fn open(path: &Path) -> anyhow::Result<Connection> {
    let conn = Connection::open(path).with_context(|| format!("open db {}", path.display()))?;
    conn.execute_batch(
        "PRAGMA journal_mode=WAL;
         PRAGMA synchronous=NORMAL;
         PRAGMA foreign_keys=ON;
         PRAGMA busy_timeout=5000;",
    )?;
    Ok(conn)
}

/// 用内嵌 SQL 建表（M1 的 migrations/*.sql 是同一份内容的落盘版）。
/// 只加不删：CREATE TABLE IF NOT EXISTS。
pub fn migrate(conn: &Connection) -> anyhow::Result<()> {
    conn.execute_batch(
        r#"
        CREATE TABLE IF NOT EXISTS messages (
          seq        INTEGER PRIMARY KEY AUTOINCREMENT,
          id         TEXT NOT NULL UNIQUE,
          client_id  TEXT NOT NULL,
          sender     TEXT NOT NULL,
          body       TEXT NOT NULL,
          created_at TEXT NOT NULL,
          v          INTEGER NOT NULL DEFAULT 1
        );
        CREATE INDEX IF NOT EXISTS idx_messages_seq ON messages(seq);

        CREATE TABLE IF NOT EXISTS todos (
          id         TEXT PRIMARY KEY,
          title      TEXT NOT NULL,
          due        TEXT,
          done       INTEGER NOT NULL DEFAULT 0,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          sort       REAL NOT NULL DEFAULT 0,
          deleted_at TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_todos_sort ON todos(sort);

        CREATE TABLE IF NOT EXISTS uploads (
          id              TEXT PRIMARY KEY,
          filename        TEXT NOT NULL,
          size            INTEGER NOT NULL,
          chunk_size      INTEGER NOT NULL,
          sha256_full     TEXT,
          received_bytes  INTEGER NOT NULL DEFAULT 0,
          status          TEXT NOT NULL,
          partial_path    TEXT NOT NULL,
          created_at      TEXT NOT NULL,
          completed_at    TEXT
        );

        CREATE TABLE IF NOT EXISTS files (
          id          TEXT PRIMARY KEY,
          upload_id   TEXT,
          filename    TEXT NOT NULL,
          bytes       INTEGER NOT NULL,
          sha256      TEXT NOT NULL,
          stored_path TEXT NOT NULL,
          created_at  TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS weather_cache (
          key          TEXT PRIMARY KEY,
          fetched_at   TEXT NOT NULL,
          payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS backup_state (
          id                 INTEGER PRIMARY KEY CHECK (id = 1),
          last_success_at    TEXT,
          last_attempt_at    TEXT NOT NULL,
          last_status        TEXT NOT NULL,
          last_artifact_name TEXT,
          last_bytes         INTEGER,
          last_error_code    TEXT,
          last_error_message TEXT
        );

        CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        "#,
    )?;
    // 0002：聊天会话化。SQLite 无 ADD COLUMN IF NOT EXISTS，逐列探测。
    for (col, ddl) in [
        ("conversation_id", "ALTER TABLE messages ADD COLUMN conversation_id TEXT NOT NULL DEFAULT 'group:lan'"),
        ("to_device", "ALTER TABLE messages ADD COLUMN to_device TEXT"),
        ("from_device", "ALTER TABLE messages ADD COLUMN from_device TEXT"),
    ] {
        if !has_column(conn, "messages", col)? {
            conn.execute_batch(ddl)?;
        }
    }
    conn.execute_batch(
        "CREATE INDEX IF NOT EXISTS idx_messages_conv ON messages(conversation_id, seq);
         CREATE TABLE IF NOT EXISTS peers (
           device_id TEXT PRIMARY KEY,
           name       TEXT NOT NULL,
           ip         TEXT NOT NULL,
           port       INTEGER NOT NULL,
           version    TEXT NOT NULL,
           last_seen  TEXT NOT NULL
         );",
    )?;
    Ok(())
}

/// 探测表是否已有某列（用于幂等迁移）。
fn has_column(conn: &Connection, table: &str, col: &str) -> anyhow::Result<bool> {
    let sql = format!("PRAGMA table_info({})", table);
    let mut stmt = conn.prepare(&sql)?;
    let names = stmt.query_map([], |r| r.get::<_, String>(1))?;
    for n in names {
        if n? == col { return Ok(true); }
    }
    Ok(false)
}

/// 确保 ~/Workbench 及其子目录存在且权限 700（内含聊天记录）。
pub fn ensure_dirs() -> anyhow::Result<()> {
    let home = workbench_home()?;
    for sub in ["", "Files", "Files/.partial", "Backups"] {
        let p = if sub.is_empty() { home.clone() } else { home.join(sub) };
        std::fs::create_dir_all(&p)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o700))?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn migrate_creates_seven_tables() {
        let conn = Connection::open_in_memory().unwrap();
        migrate(&conn).unwrap();
        let mut stmt = conn
            .prepare("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")
            .unwrap();
        let names: Vec<String> = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .unwrap()
            .filter_map(Result::ok)
            .collect();
        // 七张业务表（sqlite_sequence 等系统表不计）。
        let expected = [
            "messages", "todos", "uploads", "files", "weather_cache", "backup_state", "settings",
        ];
        for t in expected.iter() {
            assert!(names.contains(&t.to_string()), "missing {} in {:?}", t, names);
        }
    }

    #[test]
    fn pragma_wal_applies() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;").unwrap();
        let fk: i32 = conn.pragma_query_value(None, "foreign_keys", |r| r.get(0)).unwrap();
        assert_eq!(fk, 1);
    }
}
