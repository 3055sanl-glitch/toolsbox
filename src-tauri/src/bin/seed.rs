//! 造测试数据（just dev 时与 tauri dev 并行跑）。
//! 直接写 ~/Workbench/workbench.sqlite，方便本地联调待办/聊天/文件列表。

use anyhow::Context;
use rusqlite::Connection;

fn main() -> anyhow::Result<()> {
    let home = dirs::home_dir().context("no home")?.join("Workbench");
    std::fs::create_dir_all(&home)?;
    let path = home.join("workbench.sqlite");
    let conn = Connection::open(&path)?;
    conn.execute_batch(
        "PRAGMA journal_mode=WAL;
         CREATE TABLE IF NOT EXISTS todos (id TEXT PRIMARY KEY,title TEXT NOT NULL,due TEXT,done INTEGER NOT NULL DEFAULT 0,created_at TEXT NOT NULL,updated_at TEXT NOT NULL,sort REAL NOT NULL DEFAULT 0,deleted_at TEXT);
         CREATE TABLE IF NOT EXISTS messages (seq INTEGER PRIMARY KEY AUTOINCREMENT,id TEXT NOT NULL UNIQUE,client_id TEXT NOT NULL,sender TEXT NOT NULL,body TEXT NOT NULL,created_at TEXT NOT NULL,v INTEGER NOT NULL DEFAULT 1);",
    )?;

    let now = chrono::Local::now().to_rfc3339();
    for (i, title) in ["试用待办一", "试用待办二", "试用待办三"].iter().enumerate() {
        conn.execute(
            "INSERT OR IGNORE INTO todos(id,title,done,created_at,updated_at,sort) VALUES(?1,?2,0,?3,?3,?4)",
            rusqlite::params![format!("seed-todo-{}", i + 1), title, now, i as f64],
        )?;
    }
    for (i, body) in ["你好，这是测试消息", "收到，文件马上发"].iter().enumerate() {
        conn.execute(
            "INSERT OR IGNORE INTO messages(id,client_id,sender,body,created_at,v) VALUES(?1,'seed-device','测试用户',?2,?3,1)",
            rusqlite::params![format!("seed-msg-{}", i + 1), body, now],
        )?;
    }
    println!("seeded {} at {}", path.display(), now);
    Ok(())
}
