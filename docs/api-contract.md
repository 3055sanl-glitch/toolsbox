# 04 · 数据契约与 API 规格（P0 冻结）

> frozen: true ｜ 冻结日期：2026-11-27 ｜ 冻结位置：docs/api-contract.md
> 本文件是 M0 冻结的契约快照。字段只加不删；任何变更必须走 format_version / v 升级。

> **这是本包最重要的文件之一**：后期原生 App 能否「换壳不改服务端」，完全取决于本文件是否在 M0 就冻结。
> 原则：所有 `/api/*` 返回纯 JSON；WS 帧带 `v: 1`；上传用 tus 的 `Upload-Offset` 语义；不返回业务 HTML。
> 冻结后任何字段变更必须走 `format_version` / `v` 升级，禁止静默改字段。

### 变更记录 v1.1（2026-11-27，用户决策：自用 + 自动发现）

| 项 | 原设计 | 现设计 | 兼容性 |
|---|---|---|---|
| 认证 | `Authorization: Bearer <token>`，二维码携带 | **局域网自动信任，无 token**；App 仅绑回环 + 本机 LAN IP | 请求头被忽略，旧客户端仍可用 |
| 服务发现 | 扫码获取地址 | **mDNS `_workbench._tcp.local.`**，TXT 带 device_id/name/version | 新增 `/api/peers`，无删改 |
| 聊天模型 | 全局广播单房间 | **私聊（`d:<device_id>`）+ 局域网群（`group:lan`）** | Message 新增 3 字段，均有 default，旧数据视为群消息 |
| UI 主体 | 卡片式工具箱 | 微信式三栏聊天；工具收进「小程序」入口 | 纯前端变更，服务端零改 |

**威胁模型**：自用场景，同一路由器下的设备互信；不含加密与账号。若将来需在不可信网络使用，须整体升级到 v2（TLS + 设备配对），不可在本版本上打补丁。

---

## 1. 契约五条（给后期原生 App 的硬承诺）

1. **纯 JSON**：所有业务端点 `Content-Type: application/json`；`invoke` 只用于选目录、读 Keychain、系统通知等系统能力，不承载业务数据。
2. **局域网自动信任**：无 token、无二维码。App 仅绑 `127.0.0.1` + 本机 LAN IP，不监听 `0.0.0.0`、不做公网穿透；设备身份是持久 `device_id`（首次启动生成，落 `settings` 表）。v1.0 的 Bearer 头被服务端忽略（兼容旧客户端），但不再需要。
3. **tus 语义上传**：`Upload-Offset` **由服务端权威**返回，客户端不得自行推定；`URLSession` / OkHttp 都能直接实现。
4. **WS 帧带 `v`**：服务端对未知版本返回明确错误而非静默忽略。
5. **不返回 HTML**：v1.1 起 `/pair` 页面已移除，所有端点均为纯 JSON。
6. **mDNS 自动发现（v1.1 新增）**：`_workbench._tcp.local.`，TXT = `device_id`/`name`/`version`；`GET /api/peers` 返回在线设备。`peer.online`/`peer.offline`/`peers.snapshot` 三类 WS 帧实时推送。
7. **私聊定向转发（v1.1 新增）**：`POST /api/messages` 带 `conversation_id=d:<device_id>` 与 `to_device` 时，本机落库后经 HTTP `POST http://<peer_ip>:<port>/api/relay` 转发；relay 端校验 `from_device` 为外设备且 `to_device` 指向本机，落库并本地广播，**不再二次转发**（防回环）。群聊 `conversation_id=group:lan` 广播给所有在线 peer。

做到这五条，P0 的调试浏览器页与 P2 的原生 App 是同一客户端的两个实现，服务端零改动。

---

## 2. SQLite DDL（M1 建表，只加不删）

```sql
PRAGMA journal_mode=WAL;
PRAGMA synchronous=NORMAL;
PRAGMA foreign_keys=ON;
PRAGMA busy_timeout=5000;

-- ① 聊天：单调 seq 是「补漏」与「不重排」的唯一依据
CREATE TABLE messages (
  seq        INTEGER PRIMARY KEY AUTOINCREMENT,
  id         TEXT NOT NULL UNIQUE,        -- 客户端生成 UUID，幂等去重
  client_id  TEXT NOT NULL,              -- 设备/页面标识
  sender     TEXT NOT NULL,              -- 显示名
  body       TEXT NOT NULL,
  created_at TEXT NOT NULL,              -- ISO8601 +08:00
  v          INTEGER NOT NULL DEFAULT 1
);
CREATE INDEX idx_messages_seq ON messages(seq);

-- ② 待办：软删除 + 乐观锁
CREATE TABLE todos (
  id         TEXT PRIMARY KEY,           -- UUID
  title      TEXT NOT NULL,
  due        TEXT,                       -- YYYY-MM-DD 或 ISO8601，可空
  done       INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,              -- 冲突裁决依据
  sort       REAL NOT NULL DEFAULT 0,
  deleted_at TEXT                        -- NULL = 未删除
);
CREATE INDEX idx_todos_sort ON todos(sort);

-- ③ 上传任务：断点续传的服务端状态
CREATE TABLE uploads (
  id              TEXT PRIMARY KEY,
  filename        TEXT NOT NULL,
  size            INTEGER NOT NULL,
  chunk_size      INTEGER NOT NULL,
  sha256_full     TEXT,                  -- init 时可选，complete 时必填
  received_bytes  INTEGER NOT NULL DEFAULT 0,
  status          TEXT NOT NULL,         -- receiving / completed / failed
  partial_path    TEXT NOT NULL,         -- ~/Workbench/Files/.partial/<id>
  created_at      TEXT NOT NULL,
  completed_at    TEXT
);

-- ④ 已收文件（下载列表）
CREATE TABLE files (
  id          TEXT PRIMARY KEY,
  upload_id   TEXT,
  filename    TEXT NOT NULL,
  bytes       INTEGER NOT NULL,
  sha256      TEXT NOT NULL,
  stored_path TEXT NOT NULL,             -- ~/Workbench/Files/YYYY-MM-DD/<filename>
  created_at  TEXT NOT NULL
);

-- ⑤ 天气缓存（断网降级）
CREATE TABLE weather_cache (
  key          TEXT PRIMARY KEY,         -- "lat,lon"
  fetched_at   TEXT NOT NULL,
  payload_json TEXT NOT NULL
);

-- ⑥ 备份状态（面板「距上次备份 N 天」的唯一来源）
CREATE TABLE backup_state (
  id                 INTEGER PRIMARY KEY CHECK (id = 1),
  last_success_at    TEXT,
  last_attempt_at    TEXT NOT NULL,
  last_status        TEXT NOT NULL,      -- running / success / failed
  last_artifact_name TEXT,
  last_bytes         INTEGER,
  last_error_code    TEXT,
  last_error_message TEXT
);

-- ⑦ 设置（KV，配置文件里的敏感项不进这里）
CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
```

**迁移规则**：`migrations/*.sql` 纯 SQL、只加列/加表、不删不改；破坏性变更走「加新列 → 双写 → 下线旧列」；迁移文件必须进备份包 `migrations/`。

**黄历不建表**：`src-frontend/public/almanac/1901-2100.json.gz` 静态资源 + `version.json`，运行时查表。

---

## 3. 认证与配对

| 项 | 规格 |
|---|---|
| token | 首次启动生成 32 字节随机串（URL-safe base64），存 SQLite `settings`；二维码内容 `http://<lan-ip>:8787/?t=<token>` |
| 请求头 | `Authorization: Bearer <token>`；WS 用 `?token=`（浏览器 WebSocket 不能自定义头） |
| 重置 | 设置页「重置配对码」→ 旧 token 失效，已连 WS 立即断开，旧页面 401 |
| 本地豁免 | `127.0.0.1` 的 Mac 窗口本身走 `invoke` 通道，不需要 token；但调试浏览器走同一套 Bearer |
| 局域网绑定 | 默认绑探测到的 LAN IP + `127.0.0.1`；`lan_ip_override` 可指定；**不默认绑 `0.0.0.0`** |

**二维码即凭据**：不用时关闭主窗口；重置后旧二维码作废。配对成功/失败必须写日志。

---

## 4. HTTP 端点一览

所有响应统一包一层：`{"ok":true,"data":…}` 或 `{"ok":false,"error":{"code":"…","message":"…","retryable":false}}`。

| 方法 | 路径 | 用途 | 请求 / 响应要点 |
|---|---|---|---|
| GET | `/health` | 存活探针 | 无需 token（仅局域网）；`{"ok":true,"data":{"version":"0.1.0","uptime_s":…}}` |
| GET | `/pair` | 极简提示页（唯一 HTML） | 显示输码框；不含业务逻辑 |
| POST | `/api/auth/check` | 校验 token | → `{"device_id":"…"}`；失败 401 `AUTH_INVALID` |
| GET | `/api/messages?after_seq=N&limit=200` | 补漏拉取 | → `{messages:[…],"last_seq":N}` |
| POST | `/api/messages` | 发消息 | `{id,client_id,sender,body,created_at}` → `{seq}`；`id` 重复返回原 `seq`（幂等） |
| GET | `/api/todos` | 待办列表 | 默认不含 `deleted_at IS NOT NULL`；`?include_deleted=1` 可含 |
| POST | `/api/todos` | 新增 | `{title,due?,sort?}` → 完整对象 |
| PATCH | `/api/todos/{id}` | 修改 | `{title?,due?,done?,sort?,updated_at}`；`updated_at` 落后于库中则 409 `TODO_CONFLICT`，返回当前对象由用户裁决 |
| DELETE | `/api/todos/{id}` | 软删 | 写 `deleted_at`，不物理删 |
| POST | `/api/uploads/init` | 建上传任务 | `{filename,size,chunk_size,sha256_full?}` → `{upload_id,offset:0}`；同名冲突自动生成 `(1)` 后缀 |
| PATCH | `/api/uploads/{id}/chunk` | 传一块 | Header `Upload-Offset`、`Upload-Length`、`Content-Type: application/octet-stream`；Body 为块字节 + `X-Chunk-SHA256`。offset 不符返回 409 `UPLOAD_OFFSET_MISMATCH` 并给出服务端当前 `offset` |
| POST | `/api/uploads/{id}/complete` | 收尾校验 | `{sha256_full}` → 落盘、写 `files`、发系统通知、广播 `file.received`；哈希不符 422 `UPLOAD_HASH_MISMATCH` |
| GET | `/api/files?limit=100` | 收件列表 | → `{files:[…]}` |
| GET | `/api/files/{id}/download` | 下载 | `Content-Disposition: attachment`；不走业务 HTML |
| GET | `/api/weather` | 天气 | 命中 30 分钟缓存直接返回并带 `stale:false`；断网返回缓存 + `stale:true` + `fetched_at`；无缓存返回 `WEATHER_UNAVAILABLE` |
| GET | `/api/almanac?date=YYYY-MM-DD` | 黄历 | 离线查表；返回宜/忌/干支/农历/冲煞/吉神/节气 + `data_version`；越界 400 `ALMANAC_OUT_OF_RANGE` |
| POST | `/api/backup/trigger` | **手动**触发备份 | 无 body；在途时 409 `BACKUP_IN_PROGRESS`；→ `{job_id}`；最短间隔 5 分钟 |
| GET | `/api/backup/status` | 备份状态 | → `backup_state` 行 + `days_since_last_success` + 当前 job 进度 |
| GET | `/api/backup/artifacts` | 本地备份包列表 | 只列本地 `~/Workbench/Backups/`，**不列远端、不提供删除** |
| POST | `/api/backup/restore` | 从本地包恢复 | multipart 上传 zip；M3 验收用；恢复前自动先做一次当前数据快照 |

---

## 5. WebSocket 帧格式

连接：`ws://<lan-ip>:8787/ws?token=<token>&client_id=<uuid>&after_seq=<N>`。连上后服务端先发 `hello`，再按 `after_seq` 补发遗漏消息。

**服务端 → 客户端**

```json
{"v":1,"type":"hello","client_id":"…","server_time":"2026-11-27T14:30:22+08:00","last_seq":128}
{"v":1,"type":"message.new","seq":129,"id":"…","client_id":"…","sender":"Mac","body":"…","created_at":"…"}
{"v":1,"type":"todo.changed","op":"upsert|delete","todo":{…}}
{"v":1,"type":"upload.progress","upload_id":"…","received_bytes":10485760,"size":104857600,"pct":10}
{"v":1,"type":"file.received","file":{…}}
{"v":1,"type":"backup.progress","job_id":"…","stage":"freeze|pack|encrypt|propfind|put|verify|done","pct":42,"detail":"…"}
{"v":1,"type":"pong","ts":"…"}
{"v":1,"type":"error","code":"UNSUPPORTED_VERSION","message":"…","retryable":false}
```

**客户端 → 服务端**

```json
{"v":1,"type":"message.send","id":"…","sender":"…","body":"…","created_at":"…"}
{"v":1,"type":"ping","ts":"…"}
```

**规则**：`v` 未知返回 `UNSUPPORTED_VERSION` 并关闭；心跳 30s，超时 90s 断开；断开后重连带本地 `last_seq` 补漏——**这就是后期 iOS 回前台补消息的机制，产品语义不需要改**。

---

## 6. 错误码表

| code | HTTP | retryable | 场景 |
|---|---|---|---|
| `AUTH_INVALID` | 401 | false | token 错 / 已重置 |
| `AUTH_MISSING` | 401 | false | 缺 Bearer |
| `TODO_CONFLICT` | 409 | false | `updated_at` 落后，返回库中当前对象 |
| `UPLOAD_OFFSET_MISMATCH` | 409 | false | 断点续传 offset 不符，返回服务端 offset |
| `UPLOAD_HASH_MISMATCH` | 422 | false | 收完哈希不符，保留 `.partial` 供排查 |
| `UPLOAD_NOT_FOUND` | 404 | false | upload_id 不存在 |
| `WEATHER_UNAVAILABLE` | 503 | true | 断网且无缓存（面板显示「上次更新于」或明确不可用） |
| `ALMANAC_OUT_OF_RANGE` | 400 | false | 日期超出 1901–2100 |
| `BACKUP_IN_PROGRESS` | 409 | false | 已有备份在跑 / 距上次不足 5 分钟 |
| `DISK_FULL` | 507 | false | 本地剩余空间不足 |
| `DB_SNAPSHOT` | 500 | false | `VACUUM INTO` 失败 |
| `KEYCHAIN` | 500 | false | 取不到应用密码 |
| `WEBDAV_AUTH` | — | false | 401/403，提示应用密码可能已撤销 |
| `WEBDAV_413_TOO_LARGE` | — | false | 超过 500MB，自动降分卷阈值重试一次 |
| `WEBDAV_429_QUOTA` | — | false | 30min 请求配额，提示等待，不重试 |
| `WEBDAV_503_BUSY` | — | false | PROPFIND 过频，按官方建议等待约六小时 |
| `WEBDAV_VERIFY` | — | false | 200 但回读长度/哈希不符 |
| `NETWORK` | — | true | 5xx / 连接错，最多 2 次退避 |
| `UNSUPPORTED_VERSION` | — | false | WS 帧 `v` 未知 |

所有失败必须在 UI 可见、在日志可查；`backup_state.last_error_code` 必须落库。

---

## 7. 上传协议（tus 语义，最小实现）

```
C → POST /api/uploads/init  {filename,size,chunk_size,sha256_full?}
S → {upload_id, offset: 0}

C → PATCH /api/uploads/{id}/chunk
    Upload-Offset: <offset>        # 必须与服务端 received_bytes 相等
    Upload-Length: <size>
    X-Chunk-SHA256: <hex>
    <bytes>
S → {upload_id, offset: <new_offset>, received_bytes, sha256_chunk_ok: true}

… 重复 …

C → POST /api/uploads/{id}/complete {sha256_full}
S → {file:{id,filename,bytes,sha256,stored_path}}
```

- 服务端**权威**维护 `received_bytes`；客户端断线后重连先 `GET /api/uploads/{id}`（可补此端点）拿当前 offset，从那继续。
- 每块先校验 `X-Chunk-SHA256` 再追加到 `.partial/<id>`；校验失败不推进 offset。
- `complete` 时流式算全长 SHA-256，与 `sha256_full` 比对；通过后原子移动到 `Files/YYYY-MM-DD/`，同文件名自动加 `(1)`。
- 不引入 `tusd` / `tus-js-client`：只借语义，12 个端点自己写更可控。

---

## 8. 备份 manifest 契约

见 `03_` 第 6 节。恢复时**先读 `format_version` 再决定怎么解**；`parts` 数组是分卷恢复的唯一依据；`SHA256SUMS` 必须在解包前校验。

---

## 9. 冻结与变更流程

1. M0 结束时把本文件复制为仓库内 `docs/api-contract.md` 并标记 `frozen: true`。
2. 之后任何字段新增必须「只加不删」，并在 WS 帧与 `manifest.format_version` 上留痕。
3. P1（`06_`）验收标准是「不改服务端一行代码」；若届时不得不改，视为本期契约设计失败，需回溯本文件。
4. 建议把 WS 帧与上传协议抽成独立 `protocol` crate，Mac 端与未来原生端共用类型定义（Kotlin/Swift 手写镜像模型）。
