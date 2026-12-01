-- 初始迁移：七张表。只加不删；破坏性变更走「加新列 → 双写 → 下线旧列」三步。
-- 本文件与 src-tauri/src/db.rs 的 migrate() 内容一致，且必须进备份包 migrations/。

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
