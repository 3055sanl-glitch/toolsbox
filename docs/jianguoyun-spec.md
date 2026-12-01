# 03 · 坚果云 WebDAV 接入与手动备份规格

> 本文件是 M3 的唯一施工依据。核对时间 **2026-11-27**，参数均取自坚果云官方页面（链接见 `10_`）；标注「需核实」的必须由 `jianguoyun_probe.py` 实测后写回 `docs/jianguoyun-probe.md`。

---

## 1. 官方已核实的接入参数

| 项 | 值 | 来源 |
|---|---|---|
| WebDAV 服务器地址 | `https://dav.jianguoyun.com/dav/` | 坚果云帮助中心（WPS / Tampermonkey / Scanner Pro 示例一致） |
| 账号 | **注册邮箱**（不是手机号、不是昵称） | 坚果云帮助中心 |
| 密码 | **应用密码**，不是账号登录密码 | 坚果云帮助中心《第三方应用授权 WebDAV 开启方法》 |
| 应用密码生成路径 | 网页端：右上角账户名 → **账户信息 → 安全选项 → 第三方应用管理 → 添加应用密码**；移动端：设置 → 第三方应用管理 | 同上 |
| 单文件上传上限 | **500MB**（与网页端一致；私有云可调整） | 同上 |
| 请求频率（免费版） | **每 30 分钟 ≤ 600 次请求** | 同上 |
| 请求频率（付费版） | 每 30 分钟 ≤ 1500 次 | 同上 |
| 单次请求条目上限 | **750 个**（含文件与文件夹），支持分多页多次加载；未实现分页的三方工具可能同步不完整 | 同上 |
| 免费版月流量 | **上传 1GB / 月、下载 3GB / 月**，每月重置；耗尽后无法继续上传或下载 | 坚果云版本对比页 + 官方流量说明 |
| 付费版流量 | 正常使用不限上传/下载流量 | 坚果云版本对比页 |
| 高频 PROPFIND | 可能返回 `503 Service Unavailable`，官方建议**停止同步约六小时后再启用** | 官方《文件命名及 WebDAV 常见问题》 |
| 重命名已同步目录 | 被当作「删除 + 重传」，免费版会**重复消耗上传流量** | 同上 |

**这些数字直接决定了架构**：一次备份只发约 3 个请求（PROPFIND 查重 + PUT + GET 回执），相对 600 次/30min 有约 200 倍余量；restic / Kopia / Borg 的仓库模型每次备份要 PUT 数十至数百个小 blob 与索引，在坚果云的配额下几次就撞墙，且它们假设服务端支持 append-only 与索引重写——坚果云并不承诺。**因此运行时备份代码必须自己写，不引入任何备份工具。**

---

## 2. 凭据与配置

```toml
# ~/Library/Application Support/Workbench/config.toml
listen_port = 8787
lan_ip_override = ""          # 空 = 自动探测，建议在路由器做 DHCP 保留后用 home.local
files_dir    = "~/Workbench/Files"
backups_dir  = "~/Workbench/Backups"

[weather]
lat = 29.65
lon = 91.14
city = "拉萨"
cache_minutes = 30

[webdav]
endpoint = "https://dav.jianguoyun.com/dav/"
username = "you@example.com"
app_password_keychain_ref = "workbench.jianguoyun"   # 只存引用，绝不存明文
target_dir = "WorkbenchBackups"                     # 需核实是否要 MKCOL

[backup]
keep_local_n = 5
encrypt = false                # 默认关闭；开启需二次确认
max_single_part_mb = 450      # 留出 500MB 上限的安全余量
```

**硬性安全规则**
1. 应用密码写入 macOS Keychain（`security add-generic-password -s workbench.jianguoyun -a <email> -w <app_password>`），配置文件只存 service 名。
2. **配对 token 与 WebDAV 应用密码必须从备份包中排除**（连同 `config.toml` 的脱敏副本一起处理）。一份明文 zip 上传云盘等于同时交出局域网入口与云盘写权限，这是本模块最严重的风险点。
3. 应用密码可随时在坚果云网页端「撤销授权」；App 设置页应提供「重新输入应用密码」入口，撤销后旧连接立即失败并给出明确提示。
4. 探针脚本与 App 都通过**环境变量**读凭据（`JIANGUOYUN_USER` / `JIANGUOYUN_APP_PASSWORD`），不得写进任何文件、日志或 Git。

---

## 3. 开工前必跑：8 项兼容性探针

`jianguoyun_probe.py`（本包内）用最少请求完成探测，结果写 `docs/jianguoyun-probe.md`：

| # | 探测项 | 方法 | 为什么重要 |
|---|---|---|---|
| 1 | 应用密码是否区分读写权限 | 网页端查看 + 一次只读 PROPFIND | 决定能否给 App 单独最小权限 |
| 2 | `MKCOL` 是否可用 | 对 `probe/` 发一次 | 决定 `target_dir` 能否自动创建；不支持就要求用户网页端先建好 |
| 3 | `Range` 是否可用 | `GET` 带 `Range: bytes=0-1023` | 回读大文件时能否只取头部做校验，省下载流量 |
| 4 | `PROPFIND` 的 `Depth: 1` / 750 条分页 / XML 命名空间前缀 | 列目标目录并打印原始响应 | 解析 `<d:href>` 时防命名空间前缀差异 |
| 5 | 连续 PUT 是否返回 429 / 短时限流 | 连传 3 个小文件 | 决定退避策略；**不要**用大文件压测以免吃满月流量 |
| 6 | ETag 是否为内容哈希 | 对比 `PUT` 后 `HEAD`/`PROPFIND` 返回的 ETag | 若可信，回执校验可只比 ETag + Content-Length，省一次全量 GET |
| 7 | 接近 500MB 的 PUT 真实超时 | 仅当确认需要时才做，且注意免费版 1GB/月上传额度 | 决定分卷阈值与超时设置 |
| 8 | `/dav/` 后是否必须追加子目录 | 对根与 `WorkbenchBackups/` 各试一次 | 决定 PUT URL 拼接规则 |

**探针纪律**：总请求数控制在 20 次以内（远低于 600/30min）；探测产生的文件由用户在坚果云网页端手动删除，脚本**不提供 DELETE**（本产品承诺「永不远端删除」）；触发 503 时按官方建议等待，不要立即重试。

---

## 4. 九步备份流水线（M3 实现规格）

点击「立即备份」后，全程在 `tokio::spawn_blocking` 里跑，UI 立刻返回「进行中」，进度经 WS 推 `backup.progress{stage,pct}`。

| 步 | 动作 | 失败码 | 备注 |
|---|---|---|---|
| 1 | **预检**：磁盘剩余空间 > 预估 zip × 2；配置完整；Keychain 可取密码 | `DISK_FULL` / `CONFIG_MISSING` / `KEYCHAIN` | 写满用户硬盘比备份失败更糟 |
| 2 | **冻结 DB**：独立连接执行 `VACUUM INTO '<tmp>/db/workbench.sqlite'` | `DB_SNAPSHOT` | SQLite 3.27+；目标文件不能已存在，先删后写；**不要在持有写锁时调用** |
| 3 | **收集**：复制 `Files/` 快照（排除 `.partial/`）、导出脱敏 `settings.json`、生成 `SHA256SUMS` | `IO` | 迁移 SQL 文件一并纳入 |
| 4 | **写 manifest**：`format_version` / 时间 / 主机 / App 版本 / 各条目哈希与字节数 / 加密标记 / 黄历数据版本 | `MANIFEST` | `format_version` 是三年后恢复的活路 |
| 5 | **打包 + 可选加密**：zip（若 `encrypt=true` 再套 `rage` 口令加密产出 `.zip.age`） | `ZIP` / `ENCRYPT` | 加密默认关；口令不存本地，丢了就是丢了 |
| 6 | **本地留档**：成品移入 `~/Workbench/Backups/`，按 `keep_local_n` 清理**本地**旧包 | `LOCAL_KEEP` | 远端删除永远不提供 |
| 7 | **PROPFIND 查重**：列远端目录，若同名已存在则改名追加 `_1`，**绝不覆盖** | `WEBDAV_PROPFIND` / `WEBDAV_503_BUSY` | 命中 503 时按官方建议等待，不立即重试 |
| 8 | **PUT 上传**：`reqwest`，60s 超时，最多 2 次退避重试（仅 5xx / 网络错；409/413/429 不重试），整体 30 分钟硬上限 | `WEBDAV_413_TOO_LARGE` / `WEBDAV_429_QUOTA` / `NETWORK` / `WEBDAV_AUTH` | 单请求；进度经 WS 回报 |
| 9 | **GET 回执校验**：回读同一 URL，比对 `Content-Length` 与本地字节数，可选计算远端字节 SHA-256（流量敏感可关） | `WEBDAV_VERIFY` | 只信 200/201 不够——代理返回 200 但写半截是真实故障 |

**状态落库**（`backup_state`，不从远端推）：

```sql
CREATE TABLE backup_state (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  last_success_at TEXT,
  last_attempt_at TEXT NOT NULL,
  last_status TEXT NOT NULL,          -- running / success / failed
  last_artifact_name TEXT,
  last_bytes INTEGER,
  last_error_code TEXT,
  last_error_message TEXT
);
```

面板文案：≤1 天绿「今天已备份」；2–7 天黄「距上次备份 3 天」；>7 天红「距上次备份 12 天 · 建议立即备份」；`failed` 时红字显示 `last_error_code` 与可读原因。**手动触发的语义是「我点了就是要点出结果」——禁止静默重试、禁止静默成功。**

---

## 5. 500MB 上限的分卷策略（必须实现）

坚果云单文件上限 500MB，而 `Files/` 会随时间长大。规格如下：

1. 打包前估算 zip 大小；**超过 `max_single_part_mb`（默认 450MB）即分卷**，产出
   `workbench-backup-YYYYMMDD-HHMMSS.zip.001`、`.002` …
2. 每一卷独立 `PUT`，每卷都做 GET 回执；**任一卷失败则整次标记 failed**，保留本地完整包与已上传分卷（不删远端）。
3. `manifest.json` 增加 `parts:[{name, bytes, sha256}]` 与 `total_parts`；恢复脚本按 `parts` 顺序拼接后解包。
4. 面板额外提示「本次分 N 卷，预计消耗上传流量 ×MB」——免费版 1GB/月是真实约束，用户有权在点之前知道代价。
5. 若估算总量 > 当月剩余上传额度（App 不查询账号流量，仅按用户输入的可选预算提示），给出黄色警告但不阻止。
6. **不要**为了绕开 500MB 去改坚果云私有云设置、不要引入分块上传协议（WebDAV 无标准分块）；分卷是最简单可控的解。
7. 长期对策写在设置页：清理 `Files/` 或升级坚果云专业版（流量不限），而不是改备份语义。

---

## 6. 备份包结构

```
workbench-backup-20261127-143022.zip        # 或 .zip.001/.002…；加密时为 .zip.age
├── manifest.json          # 自描述快照：版本、时间、主机、条目哈希、分卷列表、加密标记
├── db/workbench.sqlite    # VACUUM INTO 产物
├── files/                 # ~/Workbench/Files 快照（排除 .partial/）
├── settings/settings.json # 脱敏配置（无 token、无应用密码）
├── migrations/            # 纯 SQL 迁移文件，恢复时可重放
├── almanac/version.json   # 黄历数据版本，便于还原当时口径
└── SHA256SUMS             # 每个文件一行哈希
```

`manifest.json` 最小字段：

```json
{
  "format_version": 1,
  "created_at": "2026-11-27T14:30:22+08:00",
  "machine": "…",
  "app_version": "0.1.0",
  "almanac_data_version": "lunar-python-1.4.x",
  "db":    {"path":"db/workbench.sqlite","sha256":"…","bytes":123456},
  "files": {"count":12,"bytes":3456789,"sha256":"…"},
  "encrypted": false,
  "parts": [{"name":"workbench-backup-…zip","bytes":…,"sha256":"…"}],
  "total_parts": 1,
  "settings_sha256": "…"
}
```

**恢复流程**（M3 验收要用）：干净机器 → 装 App → 设置页「从备份恢复」选 zip → 读 `format_version` → 校验 `SHA256SUMS` → 解包 → 用迁移重放 → 起服务核对条目数、附件数、最新一条消息时间戳 → 记录耗时为真实 RTO。

---

## 7. WebDAV 请求细节（手写三动词，不引库）

| 动词 | 用途 | 要点 |
|---|---|---|
| `PROPFIND` | 列远端目录、查重、探测 | `Depth: 1`；解析 `href` 时防命名空间前缀差异（**前缀需实测**）；750 条目需分页 |
| `PUT` | 写新文件 | `Content-Type: application/octet-stream`（或 zip）；URL 编码文件名；时间戳 + `_N` 后缀保证不覆盖 |
| `GET` | 回执校验 | 比对 `Content-Length`；可选下载算 SHA-256；`Range` 可用性见探针 #3 |

只用手写 `reqwest` 的原因：本方案只需三个动词，引入 `dav-server` 之类库会带来整套资源模型与 XML 序列化，反而遮挡坚果云的兼容面。XML 用 `serde-xml-rs` 或极简提取，但必须处理命名空间前缀差异。

**错误码映射**

| HTTP / 现象 | 错误码 | 处理 |
|---|---|---|
| 401 / 403 | `WEBDAV_AUTH` | 提示「应用密码可能已撤销」，给重新输入入口 |
| 413 / 超过 500MB | `WEBDAV_413_TOO_LARGE` | 自动降分卷阈值重试一次；仍失败则提示清理 Files |
| 429 / 30min 配额 | `WEBDAV_429_QUOTA` | **不重试**，提示等待 30 分钟或升级付费版 |
| 503（PROPFIND 过频） | `WEBDAV_503_BUSY` | 按官方建议等待约六小时，不做指数退避轰炸 |
| 5xx / 连接错 | `NETWORK` | 最多 2 次退避重试，整体 30 分钟上限 |
| 200 但长度不符 | `WEBDAV_VERIFY` | 保留本地包，标记 failed，提示用户在网页端检查该文件 |

---

## 8. 坚果云特定坑清单（写进 UI 文案与日志）

1. **免费版月上传 1GB / 下载 3GB**：一次 80MB 的备份吃 8% 上传额度；GET 回执还要再吃同等下载额度。流量敏感用户可关闭「回读算 SHA-256」，只比 `Content-Length`（或探针确认 ETag 可信后只比 ETag）。
2. **重命名 = 删除 + 重传**，会重复消耗免费版流量 → 强化「永不改名、永不覆盖」的产品承诺。
3. **PROPFIND 高频会 503 且需等约六小时** → 备份按钮加最短间隔（默认 5 分钟）与在途锁，避免用户连点。
4. **750 条目分页** → 远端备份列表超过 750 个文件时要分页 `PROPFIND`，否则「列出远端备份」显示不全。
5. **应用密码只显示一次**（生成后立刻复制） → 设置页引导文案要写清。
6. **不要用主密码** → 认证失败时优先提示「是否误用了账号登录密码」。
7. **付费版流量不限但请求频率仍为 1500/30min** → 频率限制不是流量限制，两者别混。

---

## 9. M3 验收点

1. 干净机器上仅凭一个备份包能恢复全部待办、聊天与文件，并记录 RTO。
2. 云端列出的是**多个带时间戳的包**，没有任何一个被覆盖；连续点两次备份产生两个文件。
3. 故意拔网 / 填错应用密码 / 造一个 >450MB 的 `Files/`，分别得到明确的 `NETWORK` / `WEBDAV_AUTH` / 分卷结果，且不留半截成功状态。
4. 备份包内 grep 不到配对 token 与应用密码。
5. 面板「距上次备份 N 天」在本地时间与重启后都正确；本地 `Backups/` 保留 N 份策略生效。
6. 全程请求数 ≤ 5 次（单卷时 3 次），路由器侧确认没有云→家的入站连接。
7. 删掉家里一个文件，坚果云副本里的那份仍可取出；恢复后条目数、附件数、最新消息时间戳与删前一致。
