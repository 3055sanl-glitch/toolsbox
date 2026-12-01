# AGENTS.md · 仓库级永久约束

> 本文件是给 AI 编码助手（workbudyai 及后续任何 agent）的最高优先级约束。**与任何「业界惯例」「更简单的做法」「顺手加一下」冲突时，以本文件为准。**
> 适用项目：macOS Intel「个人工作台」App ｜ 定稿 2026-11-27 ｜ 定位与安全模型更新 2026-11-30（v0.6.17）

> **定位（v0.6.17 起，最高优先级）**：个人中枢 = **局域网协作 + 娱乐聚合 + 效率工具**。
> 聊天只是协作入口，**不得再被描述为「主体」或「核心」**；一级栏目固定为
> 中枢 / 协作 / 娱乐 / 工具 / 设置，中枢首页不承担社交叙事。
> **安全模型**：回环免验、局域网需 `X-Workbench-Token`；不返回 CORS 头。

---

## 1. 项目边界（不可扩）

| 项 | 值 |
|---|---|
| 交付物 | **一个** `个人工作台.dmg`，target `x86_64-apple-darwin` |
| 进程模型 | **两个进程**：SwiftUI 主程序 + App 拉起的 `workbench-server` 守护进程（axum + SQLite），共享同一数据目录；不开第二个业务进程 |
| 数据主 | `~/Workbench/`：`workbench.sqlite`、`Files/`、`Backups/`；配置在 `~/Library/Application Support/Workbench/config.toml` |
| 网络 | 仅回环 + 本机 LAN IP 监听；**零公网入站、零端口映射、无 VPN、无穿透**；出站仅 Open-Meteo、坚果云 WebDAV，以及用户主动触发的订阅抓取 |
| 手机端（本期） | **不做 Android / iOS**。内嵌响应式 Web 页仅用于本机调试与局域网临时访问，不视为移动端产品、不申请移动权限、不做推送 |
| 手机端（后期） | 走**原生 App 模式**，路线见 `06_`；本期只需保证 `04_` 的数据契约干净 |
| WebDAV | **固定坚果云** `https://dav.jianguoyun.com/dav/`；账号=注册邮箱；密码=应用密码（存 macOS Keychain） |
| 备份 | **手动点击触发**；只写追加、带时间戳、永不覆盖、不提供远端删除；不做定时 / 自动 / 增量仓库 |
| 五栏能力 | 中枢（聚合首页）· 协作（局域网会话 / 设备）· 娱乐（订阅聚合 / 一起看）· 工具（待办 / 快传 / 便签 / 资源监控）· 设置（身份 / 令牌 / 备份） |
| 安全边界 | 回环免验；局域网敏感接口需 `X-Workbench-Token`；免验仅 `/health`、`/api/relay`、`/api/watch/*`；**不返回 CORS 头** |

---

## 2. 技术栈锁定

| 层 | 选型 | 备注 |
|---|---|---|
| 桌面壳 | **SwiftUI**（`src-swift/`） | 纯原生，无 WebView 承载界面；`scripts/build_swift_app.sh` 产出 dmg |
| 界面素材 | SwiftUI `Path` 矢量图标 + OpenMoji 头像 | 不引入图片资源包、不引入 Electron |
| HTTP / WS | `axum` + `tokio::sync::broadcast` | `WebSocketUpgrade` 官方示例改；`tokio-tungstenite` 仅 Rust 侧需要时 |
| DB | `rusqlite` + WAL + `refinery` 迁移 | 不用 ORM；迁移文件是纯 SQL 且必须进备份 manifest |
| 配置 / 序列化 | `serde` + TOML / JSON | 应用密码只存 Keychain 引用 |
| HTTP 客户端 | `reqwest` | 天气 GET、WebDAV PUT/GET/PROPFIND；**不引 WebDAV 库** |
| 校验 | `sha2`（SHA-256） | 分块流式哈希 + 收完核全长 |
| 日志 / 错误 | `tracing` + `anyhow` / `thiserror` | handler 里禁止 `unwrap()` |
| 加密（可选） | `rage`（age 格式） | 默认关闭；开启需二次确认 |
| 打包 | Tauri bundler → `create-dmg` 后处理；`xcrun notarytool` + `stapler` | `gon` 已归档，禁止进 CI |
| CI | `runs-on: macos-15-intel` | `macos-13` / `macos-14` 已退役；不要交叉编译 |

---

## 3. 目录约定

```
workbench/
├── AGENTS.md                     # 本文件（放入仓库根）
├── docs/
│   ├── api-contract.md           # 04_ 的副本，P0 冻结
│   ├── jianguoyun-probe.md       # 探针结果（实测后写回）
│   ├── android-lan-permission.md # P1 前用真机核实
│   └── THIRD_PARTY_LICENSES.md   # cargo about 生成
├── src-tauri/                    # Rust 主进程
│   ├── src/{main,server,db,chat,upload,weather,almanac,backup,webdav,error}.rs
│   └── tauri.conf.json
├── src-frontend/                 # 一套前端
├── migrations/                   # 纯 SQL，只加不删
├── tools/
│   ├── gen_almanac.py            # 构建期（MIT 库），产物进 src-frontend/public/almanac/
│   └── seed.rs                   # 造测试数据
├── refs/                         # 只读参考区，.gitignore，禁止进 Cargo.toml / CI
├── tests/
└── .github/workflows/release.yml
```

**路径规则**：所有路径用 `dirs::home_dir()` / `data_dir()` 解析，禁止硬编码 `/Users/xxx`；`~/Workbench/*` 首次启动自动创建并 `chmod 700`（内含聊天记录）。

---

## 4. 代码规范

1. **契约优先**：`/api/*` 全部返回纯 JSON；局域网认证用 `X-Workbench-Token`（回环免验），WS 帧带 `v: 1`，上传用 tus 的 `Upload-Offset` / `Upload-Length` 语义。业务数据**不走 Tauri `invoke`**（`invoke` 只用于选目录 / 读 Keychain / 系统通知等系统能力）。见 `04_`。
2. **SQLite**：`PRAGMA journal_mode=WAL; synchronous=NORMAL; foreign_keys=ON; busy_timeout=5000;`；备份用独立连接 `VACUUM INTO`（目标文件不存在，先删后写）。
3. **迁移**：只加列 / 加表，不删不改；破坏性变更走「加新列 → 双写 → 下线旧列」三步。
4. **错误处理**：库层用 `thiserror` 定义 `WorkbenchError`，命令层用 `anyhow::Context`；所有错误最终映射为 `{error:{code,message,retryable}}`；失败必须对用户可见，**禁止静默重试、禁止静默成功**。
5. **必记日志五类**：配对成功/失败、上传 init/complete/校验失败、WS 连接与断开（带 client_id）、备份每阶段耗时与结果、WebDAV 每次请求状态码与耗时。文件日志 JSON 行，滚动 5×10MB。
6. **安全**：局域网令牌与 WebDAV 应用密码**必须排除在备份包之外**；服务只绑回环 + LAN IP，禁止绑 `0.0.0.0`；新增任何 `/api/*` 默认受令牌保护，只有跨设备能力（relay / watch）可进免验白名单，且必须在 README 写明。
7. **测试三层**：Rust 集成测试（随机端口起 axum 打全链路）、Playwright 双浏览器上下文测 WS 广播与断点续传、**直接打开 `.sqlite` 断言行数与字段**（本地优先架构的红利，不需要 mock）。
8. **License 机制化**：CI 跑 `cargo deny check licenses`，允许清单仅 MIT / Apache-2.0 / BSD-2 / BSD-3 / MPL-2.0 / CC0 / Unicode-DFS-2016；任何 GPL / AGPL / 无 License 依赖直接让 PR 红。`THIRD_PARTY_LICENSES.md` 由 `cargo about` 生成并随 dmg 分发。

---

## 5. 明确禁止（Agent 不得擅自加回）

Syncthing 自动同步 · restic / Kopia / Borg / Duplicati 作为运行时 · 自建 dufs / Nextcloud 作为 WebDAV 目标 · Tailscale / 任何 VPN 或公网穿透 · 投屏 / 远控（RustDesk 等） · Homepage / Heimdall 聚合盘 · Joplin / 任何知识库 · 账号体系 / OAuth / 用户表 · vikunja / AppFlowy / Matrix-Synapse / Rocket.Chat / Zulip 服务端 · `cnlunar` / `pyLunarCalendar` 进产物 · 无 License 的 sxtwl 封装 · `gon` · Electron / appdmg / electron-builder · tusd / tus-js-client 作为依赖 · 自签 TLS 做局域网加密 · CRDT / Automerge / Yjs 做待办合并 · APNs / FCM 远程推送 · 任何 Redis / Docker / 外部数据库服务。

**每一项的排除理由见 `08_风险_待决_排除清单.md`；要加回，先推翻理由。**

---

## 6. 遇到不确定时

- 标注「需核实」的事实（Android 17 权限常量、坚果云 MKCOL/Range/ETag/429/月流量、`notify` crate License、`qrcode` crate 归属、部分 UI 项目 License）**必须探针实测或查官方原文**，禁止凭印象补全；结论写回 `docs/`。
- 需求出现歧义时，按「更少的进程、更少的出站、更可搬走的数据」方向取舍，并在回复里列出所舍弃的选项。
- 每阶段结束，逐条跑 `09_验收清单_checklist.md` 并把勾选结果贴出来；未全绿不得进入下一阶段。

---

## 7. 一句话元规则

**是否引入第二个进程？是否需要公网？是否在 `~/Workbench/` 之外产生不可搬走的状态？** 三问有一答「是」，就不加。
