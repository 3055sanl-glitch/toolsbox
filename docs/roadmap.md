# 05 · 开发路线 M0–M4 与验收

> 施工顺序不可跳：**M0 骨架 → M1 数据底座+面板 → M2 聊天+快传 → M3 手动备份 → M4 打磨分发**。
> 每阶段结束必须逐条跑 `09_验收清单_checklist.md` 并把勾选结果贴出；未全绿不得进入下一阶段。

---

## 开工前置（不属于任何阶段，但必须先完成）

| # | 动作 | 产出 | 验收 |
|---|---|---|---|
| P-1 | `bash refs_clone.sh` 建立只读参考区 | `refs/`，含 `refs/README.md`（记录来源 commit 与抓取日期） | `refs/` 已进 `.gitignore`；未进 `Cargo.toml` / CI；GPL 目录带 `READ_ONLY_DO_NOT_LINK.txt` |
| P-2 | `python3 jianguoyun_probe.py`（凭据用环境变量注入） | `docs/jianguoyun-probe.md` | 8 项探针全部有实测结论；总请求 ≤20 次；脚本不含 DELETE |
| P-3 | `python3 gen_almanac.py`（`lunar-python` MIT 库，构建期） | `src-frontend/public/almanac/1901-2100.json.gz` + `version.json` | 抽 100 天与 GPL 库交叉验证；产物 gzip 约 3–4MB；运行时无 Python 依赖 |
| P-4 | 冻结 `04_` 为 `docs/api-contract.md` | 契约文件标 `frozen: true` | 五条契约逐条确认；`protocol` crate 骨架建好 |

> **P-2 未落盘前禁止实现 M3。P-3 未跑通前禁止做黄历卡。**

---

## M0 · 骨架跑通（不写业务）

**输入**：`AGENTS.md`、`01_`、`04_`；一台真实 Intel Mac。
**产出文件**：`src-tauri/{Cargo.toml,tauri.conf.json,src/main.rs,src/server.rs}`、`src-frontend/index.html`、`.github/workflows/release.yml`、`justfile`。

**任务卡**
1. Tauri 2 菜单栏 App：tray-icon、主窗口、`LSUIElement` 自启不抢焦点、`tauri-plugin-autostart`。
2. `main` 里 `tokio::spawn` 起 axum，绑 `127.0.0.1` + 探测到的 LAN IP；`AppState` 共享。
3. 首次启动生成随机配对 token 落 `settings`，主窗口渲染二维码 + `home.local:8787` + 配对码；「重置配对码」按钮。
4. `/health`、`/pair`、`/api/auth/check` 三个端点；Bearer 校验中间件。
5. CI 用 `runs-on: macos-15-intel`，`rustup target add x86_64-apple-darwin`，`tauri build --target x86_64-apple-darwin`，产出 dmg。

**验收**（对应 checklist M0）
- [ ] Intel 真机双击 dmg → 拖入 /Applications → 首次启动 → 菜单栏图标出现。
- [ ] Mac 重启后 App 自启且服务恢复；`curl http://127.0.0.1:8787/health` 返回 JSON。
- [ ] 调试浏览器扫码能打开页面；带旧/错 token 的请求 401。
- [ ] 重置配对码后旧页面立即 401、已连连接断开。
- [ ] 手机/另一台机器关 Wi-Fi 走蜂窝时该 LAN 地址**不可达**（零公网入站的核心验收）。
- [ ] `netstat` 无意外 `0.0.0.0` 监听；路由器无端口映射、无 UPnP、无 DMZ。
- [ ] `cargo deny check licenses` 通过（CI 红灯机制已生效）。

**禁止**：写任何业务逻辑、写移动端代码、接外网服务、引第二个进程。

---

## M1 · 数据底座 + 三张卡

**输入**：`04_` 的 DDL 与端点、`03_` 的天气/黄历口径；P-3 生成的黄历 JSON。
**产出文件**：`src/db.rs`、`migrations/*.sql`、`src/{chat,todo,weather,almanac}.rs`、`src-frontend/{panel.js,cards/*}`、`tools/seed.rs`。

**任务卡**
1. SQLite 建表 + WAL + `refinery` 迁移；`just dev` 同时起 `tauri dev` 与 `cargo run --bin seed` 造测试数据。
2. 待办 CRUD + `todo.changed` WS 广播 + `updated_at` 乐观锁（冲突 409 返回当前对象由用户裁决）。
3. 天气卡：`reqwest` → Open-Meteo（拉萨 29.65/91.14、`timezone=auto` 需实测），30 分钟缓存落 SQLite，界面带 `Open-Meteo (CC BY 4.0)` 署名链接；断网显示「上次更新于 ××」。
4. 黄历卡：纯前端查 `1901-2100.json.gz`，显示宜/忌/干支/农历/节气 + 「数据版本：lunar-python v×」；越界明确报错。
5. 面板三卡**独立降级**：天气取数失败不拖垮另外两卡。

**验收**（对应 checklist M1）
- [ ] `sqlite3 ~/Workbench/workbench.sqlite ".tables"` 能看到七张表；PRAGMA 四项已生效。
- [ ] 飞行模式下待办与黄历照常可用；天气显示「上次更新于」而非空白或弹窗。
- [ ] 两个浏览器上下文同时改待办，另一方即时收到 `todo.changed`；制造 `updated_at` 落后得到 409 与当前对象。
- [ ] 黄历抽 100 天与 `cnlunar`（只读区）交叉验证，记录差异口径；构建产物中 grep 不到任何 GPL 代码。
- [ ] 用 `sqlite3` 命令行能直接读出全部待办（可搬走性验证）。
- [ ] 迁移文件是纯 SQL 且已在 `migrations/`；破坏性变更三步法写进注释。

**禁止**：CRDT / Automerge / Yjs、统一数据网关、把黄历做成运行时 Python 依赖、天气卡用定位权限。

---

## M2 · 聊天 + 文件快传（核心阶段）

**输入**：`04_` 的 WS 帧与上传协议；`refs/localsend/{server,cli,CODE_SIGNING.md}`、`refs/localsend-protocol/README.md`、`refs/tusd/pkg/handler/`。
**产出文件**：`src/{ws,chat,upload,files}.rs`、`src-frontend/{chat.js,transfer.js}`、`tests/integration_lan.rs`、`tests/e2e.spec.ts`。

**任务卡**
1. WS `/ws`：`hello` + `after_seq` 补漏、单调 `seq`、幂等 `id`、30s 心跳 / 90s 超时、未知 `v` 明确报错。
2. 聊天消息落库并广播 `message.new`；**不做离线队列**，UI 明示「页面开着才能收消息」。
3. 上传：`init → PATCH(Upload-Offset) → complete`，每块 `X-Chunk-SHA256`、全长 SHA-256、`.partial` 目录、原子落盘、同名 `(1)`。
4. 收件完成发系统通知（`tauri-plugin-notification`）、写 `files` 表、广播 `file.received`；面板每 5s 轮询目录 mtime 兜底（**不用 `notify` crate，License 未核实**）。
5. 下载端点 `GET /api/files/{id}/download`；不返回 HTML。
6. 三层测试：Rust 集成测试（随机端口起 axum 打全链路）、Playwright 双上下文测 WS 与断点续传、直接开 `.sqlite` 断言行数。

**验收**（对应 checklist M2）
- [ ] 200MB 文件传到一半断网，重连后从服务端 `offset` 续传成功，无重复文件、无半截文件留在正式目录。
- [ ] 篡改一块字节 → 该块被拒且 offset 不推进；`complete` 哈希不符 → 422 且 `.partial` 保留。
- [ ] 两个浏览器上下文同时在线，消息都经 Mac 转发、`seq` 单调、刷新后用 `after_seq` 补回遗漏。
- [ ] 打开路由器 AP 隔离 / 关本地网络权限时给出**明确报错**而不是无限转圈。
- [ ] 系统通知在「收到文件」时出现；日志里能查到 init/complete/校验失败与 WS 断开（带 client_id）。
- [ ] 所有 handler 无 `unwrap()`；错误统一 `{error:{code,message,retryable}}`。
- [ ] `cargo deny` 仍全绿。

**禁止**：Syncthing 式双向同步、离线投递队列、自签 TLS、tusd 作为依赖、把文件元信息塞进专有格式。

---

## M3 · 手动备份到坚果云

**输入**：`03_` 全文、`docs/jianguoyun-probe.md`（P-2 结果）、`04_` 的 manifest/错误码契约。
**产出文件**：`src/{backup,webdav}.rs`、`src-frontend/backup.js`、`tests/restore.rs`、`docs/restore-runbook.md`。

**任务卡**
1. 九步流水线（冻结 → 收集 → manifest → 打包/加密 → 本地留档 → PROPFIND 查重 → PUT → GET 回执 → 状态落库），全程 `spawn_blocking`，WS 推 `backup.progress`。
2. 只写追加：`workbench-backup-YYYYMMDD-HHMMSS.zip`，同名改 `_1`；**不提供远端删除**；最短间隔 5 分钟 + 在途锁。
3. >450MB 自动分卷（`03_` 第 5 节），manifest 记 `parts`，恢复按顺序拼接。
4. 状态表 `backup_state` + 面板「距上次备份 N 天」三级配色 + 失败显示错误码。
5. 可选 `rage` 加密（默认关，二次确认「口令不存本地、丢了就是丢了」）。
6. 「从备份恢复」：读 `format_version` → 校验 `SHA256SUMS` → 解包 → 重放迁移 → 核对条目数/附件数/最新消息时间戳；恢复前自动先快照当前数据。

**验收**（对应 checklist M3）
- [ ] 干净机器仅凭一个备份包恢复全部待办、聊天与文件，记录 RTO。
- [ ] 连续点两次备份，坚果云出现**两个**带时间戳的文件，无覆盖；本地 `Backups/` 保留 N 份。
- [ ] 造 >450MB 的 `Files/` → 自动分卷、每卷独立 PUT + GET、任一卷失败整次标 failed。
- [ ] 拔网 / 填错应用密码 / 造 >500MB 单文件，分别得到 `NETWORK` / `WEBDAV_AUTH` / `WEBDAV_413_TOO_LARGE`，UI 与日志都可见，无静默成功。
- [ ] 备份包内 grep 不到配对 token 与应用密码；Keychain 里才有密码。
- [ ] 单卷一次备份总请求 ≤5（正常 3 次）；路由器侧云→家入站连接为 0。
- [ ] 删掉家里一个文件，坚果云副本仍可取回；恢复后条目/附件/时间戳与删前一致。
- [ ] 面板在重启后仍正确显示天数；`failed` 状态红字带错误码。

**禁止**：定时/自动/增量仓库、restic/Kopia/Borg/Duplicati 运行时、远端删除、把云端副本当工作目录、静默重试。

---

## M4 · 打磨与分发

**输入**：`07_` 全流程、`08_` 的风险与待决结论。
**产出文件**：`src-frontend/settings.js`、`docs/README.md`（安装首屏）、`docs/THIRD_PARTY_LICENSES.md`、签名/公证脚本、发布 workflow。

**任务卡**
1. 首次引导：生成应用密码的坚果云路径说明、Keychain 写入、配对二维码、备份目标目录（探针 #2/#8 结论决定能否自动建）。
2. 设置页：监听端口 / LAN IP 覆盖 / 天气经纬度 / 黄历数据版本 / 重置配对码 / 应用密码重录 / 备份保留份数 / 加密开关。
3. 日志与错误可见性：五类必记事件、JSON 行滚动日志、设置页「打开日志」。
4. 自用路径：`codesign --sign -` 或 ad-hoc + README 首屏写清 `xattr -dr com.apple.quarantine`（macOS 15 起 Control+点击绕过已移除）。
5. 分发路径：Developer ID 签名 → `notarytool submit --wait` → `stapler staple` **钉到 .dmg**（zip 不能 staple）。
6. 真实 Intel Mac 六步验证：拖入 /Applications → 首次启动 → 菜单栏出现 → 调试页连通 → 传 100MB 文件 → 触发一次备份。

**验收**（对应 checklist M4）
- [ ] 一台没装开发工具的 Intel Mac 按 README 正常装好并跑完 M1–M3 全链路。
- [ ] 未公证包在 macOS 15+ 上按 README 一行命令能打开；公证包离线首次打开也不被 Gatekeeper 拦。
- [ ] `cargo about` 生成的 `THIRD_PARTY_LICENSES.md` 随 dmg 分发，含 Open-Meteo CC BY 4.0 署名与 6tail MIT 声明。
- [ ] `cargo deny` / `cargo clippy` / 三层测试在 CI 全绿。
- [ ] 关于页版本号与 `Cargo.toml`、`tauri.conf.json`、`manifest.app_version` 三处一致。

---

## 阶段依赖图

```mermaid
flowchart LR
  P[前置 P-1~P-4] --> M0 --> M1 --> M2 --> M3 --> M4
  P -. 冻结契约 .-> M2
  P -. 探针结论 .-> M3
  M4 -. 服务端零改动 .-> P1[后期 P1 原生壳]
```

**M2 与 M3 可并行编码但不可并行验收**：两者都依赖 `AppState` 与 WS 广播通道，建议 M2 先合入再上 M3，避免故障归因困难。

---

## 测试用例清单（给 workbudyai 直接实现）

| 编号 | 用例 | 期望 |
|---|---|---|
| T-01 | 无 token 访问 `/api/todos` | 401 `AUTH_MISSING` |
| T-02 | 重置配对码后旧 token | 401 `AUTH_INVALID`，WS 断开 |
| T-03 | 重复 POST 同一 `id` 的消息 | 返回原 `seq`，不产生两条 |
| T-04 | 两个上下文并发改同一 todo | 一方 409 `TODO_CONFLICT` 并拿到当前对象 |
| T-05 | 上传中杀进程再重启 | `GET /api/uploads/{id}` 返回 offset，续传成功 |
| T-06 | 篡改一块 | 该块拒收，offset 不推进 |
| T-07 | 断网时天气 | 返回缓存 + `stale:true` + `fetched_at` |
| T-08 | 黄历查 1899 / 2101 | 400 `ALMANAC_OUT_OF_RANGE` |
| T-09 | 连续两次备份 | 两个文件，无覆盖 |
| T-10 | 备份包 >450MB | 分卷 + `parts` 完整 + 恢复成功 |
| T-11 | 应用密码填错 | `WEBDAV_AUTH`，日志不留密码 |
| T-12 | 备份包明文检索 | grep 不到 token / 应用密码 |
| T-13 | 恢复后核对 | 条目数、附件数、最新消息时间戳一致 |
| T-14 | 关 Wi-Fi 走蜂窝 | LAN 地址不可达 |
| T-15 | `cargo deny` 加一个 GPL 依赖 | CI 红灯（机制验证） |
