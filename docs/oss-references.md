# macOS Intel「个人工作台」开源借鉴深度清单

> 核对时间：**2026-11-27**。所有仓库的 License、语言、最后推送时间均通过 GitHub REST API 于当日实取；Apple / 坚果云 / SQLite 事实取自官方页面原文。凡未能从一手来源确认的，正文中显式标注「**需核实**」，不做推测。目标平台固定为 `x86_64-apple-darwin`，单交付物，零公网入站。

## 摘要：五条最影响施工的结论

**第一，架构上唯一不可妥协的借鉴源是 LocalSend，但它只能借不能抄。** LocalSend 仓库（`localsend/localsend`，Dart + Rust，Apache-2.0，最后推送 2026-11-24）把「LAN 内一台机器起 HTTP 服务、其他端发现并双向传文件」这条链路做完了，仓库里 `server/`、`cli/`、`rust-toolchain.toml`、`CODE_SIGNING.md` 都是可直接对照的工业化样本；它的协议仓库 `localsend/protocol` 目前是 **Protocol v2.2**，默认 multicast `224.0.0.0/24`（因为部分 Android 拒绝其他组播段）、UDP 与 HTTP 同端口 **53317**、fingerprint 在 HTTPS 下取证书 SHA-256、明文 HTTP 下取随机串[8]。但它的发现层是「多方对等 + 每端起服务」，本产品是「Mac 单点 hub、手机端只当浏览器」，把它的服务端模型整体搬进来会直接违反「单进程内嵌 axum」的硬约束。**正确姿势是：协议文档通读一遍，代码只精读 `server/` 与证书/fingerprint 相关文件，发现层重写为「Mac 单播公告 + 二维码手输兜底」。**

**第二，黄历是全清单唯一的硬 License 冲突点，必须在写第一行代码前定掉。** `6tail/lunar-python`（MIT，702★，最后推送 2026-11-05）以及同作者的 `lunar-javascript` / `lunar-typescript` / `lunar-java` / `lunar-csharp` / `lunar-go` / `tyme4ts` **全部是 MIT**，闭源商用无碍，是本模块的首选；而 `cnlunar`（宣称依据《钦定协纪辨方书》推导）与 `pyLunarCalendar` 是 **GPL-3.0**，一旦把其算法或数据编进闭源 `.dmg` 就构成传染，**在本项目中只能用于交叉验证，不得进入构建产物**；`sxtwl` 系列更麻烦——`yuangu/sxtwl_cpp` 是 BSD-3-Clause 可用，但中文圈流传最广的若干封装仓库 **没有 License 字段**（`skydancep/sxtwl`、`warmb2009/sxtwl_swig_py` 等），无 License 即默认保留所有权利，一律排除。落地方案：**用 MIT 库的算法在构建期（而非运行期）预生成 1901–2100 静态 JSON，运行时零依赖查表**，这样既拿到离线与毫秒级响应，也让「闭源分发 + 无 GPL 代码」同时成立。

**第三，坚果云的配额数字决定了备份方案只能是「手动 PUT 时间戳 zip」，restic 仓库方案在数学上就不成立。** 坚果云官方帮助中心明确：WebDAV 需**应用密码**（不用账号主密码）；单文件上传上限 **500MB**；**免费版每 30 分钟不超过 600 次请求，付费版 1500 次**；单次请求返回的文件+文件夹条目上限 **750 个**（支持分页）[9]。restic / Kopia 这类快照仓库的每次备份要 PUT/GET 数十到数百个小 blob 加索引，在 600 次/30min 的配额下，几次备份就撞墙，而且 restic 的仓库假设是「服务端支持 append-only 与并发索引重写」，坚果云 WebDAV 并不承诺这点。**本方案一次备份只发 3 个请求（PROPFIND 列目录 + PUT 一个 zip + GET 回读校验），配额余量约 200 倍**，这是选型理由而非妥协。

**第四，Intel 交付物的保质期有明确终点，CI 标签必须现在就改。** GitHub 官方 runner-images 表当前给出 x64 macOS 标签为 `macos-15-intel`、`macos-26-intel`、`macos-15-large`、`macos-26-large`；**macOS 14 镜像已于 2026-11-02 从 GitHub Actions 退役**（Azure DevOps 侧延到 2026-11-23）[1]。同时多方报道一致指向 Apple 已宣布 **macOS 26 Tahoe 是最后一个支持 Intel Mac 的主版本，macOS 27 起仅支持 Apple Silicon**[2]。这意味着 `x86_64-apple-darwin` 交付物的现实维护窗口大约到 2028 年秋（Intel Mac 安全更新截止），CI 里写 `macos-13` 的旧模板今天就已经跑不起来，**必须改成 `macos-15-intel`**。另外 `mitchellh/gon` 已于 **2023-10-31 归档**，不要再写进新 CI；公证走 `xcrun notarytool submit --wait` + `stapler staple`，且 **zip 能公证但不能 staple**，只有 `.dmg` / `.app` 可 staple[3]。

**第五，后期原生 App 的协议层今天就能锁死，真正欠债的是后台与系统能力。** Tauri 官方插件矩阵显示 `sql`、`upload`、`http`、`websocket`、`notification`、`log`、`store` 全平台覆盖（含 iOS/Android），而 `autostart`、`updater`、`window-state`、`positioner`、`single-instance` 在移动端 **明确不支持**[4]。所以「Mac 端 axum + WebSocket 的 JSON 契约 + 分块上传 HTTP 契约」从 P0 浏览器调试页起就不要改，P1 换 Tauri Mobile 只是换壳；P2 才需要原生去补前台服务、系统文件提供器、APNs。**iOS 侧强制项**：`NSLocalNetworkUsageDescription`（iOS 14.0+ / macOS 11.0+ 起，任何直接或间接使用本地网络的 App 都必须写，含 Bonjour 与直接单播/组播）[5]，并配合 `NSBonjourServices` 白名单；**Android 侧**：Android 17 已引入「本地网络保护」，App 不能再未经同意扫描家庭 Wi-Fi[6]，权限常量与 targetSdk 的精确对应关系在本次核对中**未能取得 Android 官方文档原文（developer.android.com 被网络策略拦截），标注为需核实**，施工前必须自行打开官方 behavior-changes 页确认权限名与失败症状（TCP 连接超时 / UDP EPERM）。

![28 个候选项目的 License 风险分级](figures/fig_license.png)

*图 1：候选项目按复用风险分三档。数据来源：GitHub API `license.spdx_id` 字段，2026-11-27 实取；分类口径见「License 风险分级」章。*

## 模块 → 首选借鉴项目 → 是否可直接复用 总表

| 模块 | 首选借鉴项目 | License | 可直接复用代码？ | 关键理由 / 限制 |
|---|---|---|---|---|
| 桌面壳 + 菜单栏 | `tauri-apps/tauri` v2 + `tauri-apps/plugins-workspace` | Apache-2.0 / MIT | ✅ 是，作为依赖 | tray-icon 在主进程 Rust 侧，菜单栏行为由 Tauri 提供；插件按平台矩阵选 |
| 内嵌 HTTP/WS | `tokio-rs/axum` | MIT | ✅ 是，作为依赖 | 与 tokio 生态同构，`WebSocketUpgrade` 官方示例可直接改 |
| WS 客户端 / 心跳重连 | `snapview/tokio-tungstenite` | MIT | ✅ 是 | 仅当 Rust 侧需要客户端；浏览器端用原生 WebSocket |
| 发现与配对协议 | `localsend/protocol` v2.2 | 无 License 字段（**需核实**，仅读文档） | ⚠️ 只读文档 | 借 fingerprint、announce/response 字段与「一方起服务」的降级思路 |
| 全链路参照实现 | `localsend/localsend` | Apache-2.0 | ⚠️ 部分 | 精读 `server/`、`cli/`、`CODE_SIGNING.md`；发现层与 UI 不搬 |
| mDNS/Bonjour | `keepsimple1/mdns-sd` | Apache-2.0 | ✅ 是，作为依赖 | 纯 Rust，支持 macOS；但浏览器页无法发 mDNS，Mac 侧广播 + 二维码兜底 |
| 二维码 | `qrcode` crate（`kennytm/qrcode-rust`） | MIT | ✅ 是 | 生成配对方 `http://<lan-ip>:8787/?t=<token>`；**仓库归属需核实** |
| 聊天模型与广播 | Matrix/Synapse、Zulip | Apache-3.0 修订 / 多（**均需核实**） | ❌ 否，仅借概念 | 只借「事件 ID 幂等 + 单调 seq + 不重排」三条不变量，不引服务端 |
| 文件快传 | `tus/tusd` + `tus/tus-js-client` | MIT | ⚠️ 借协议不引服务端 | tus 的 `Upload-Offset` / `Upload-Length` 语义值得照抄；Go 服务端不引 |
| 校验与流式哈希 | `sha2`、`blake3`、`async-stream` | MIT/Apache 或 CC0（**逐 crate 需核实**） | ✅ 是 | 分块流式 SHA-256，落盘后核全长哈希 |
| 天气数据源 | Open-Meteo（HTTP API） | 数据 **CC BY 4.0**，服务端 AGPLv3 | ✅ 是（仅 HTTP GET） | 无 key、非商用免费；**必须带署名链接**，30 分钟缓存+「上次更新于」 |
| 天气 UI/降级 | `Glance` / `Homepage` 天气组件 | **均需核实**（Glance 非 MIT 说法需查） | ❌ 否，借 UI | 只借「陈旧数据仍可见 + 明确标注时间」的降级交互 |
| 黄历（首选） | `6tail/lunar-python` 等 6tail 全家桶 | **MIT** | ✅ 是，构建期调用 | 仅在 build 脚本里跑，产出静态 JSON 进包；运行时不带 Python/JS |
| 黄历（排除） | `cnlunar` / `pyLunarCalendar` | **GPL-3.0** | ❌ 否 | 与闭源 dmg 冲突，只可用于结果交叉验证 |
| 黄历（谨慎） | `yuangu/sxtwl_cpp` | BSD-3-Clause | ⚠️ 可用但非必要 | 其他 sxtwl 封装多数**无 License**，一律不碰 |
| 待办数据模型 | `GothenburgBitFactory/taskwarrior` | MIT | ⚠️ 仅借模型 | 借「UUID 主键 + 时间戳语义 + 软删除」；不引 CLI |
| 待办 UI 参照 | `johannesjo/super-productivity` | **需核实**（仓库本次重定向未取到） | ❌ 否 | 借交互密度与快捷键，不读代码 |
| 待办（排除） | `go-vikunja/vikunja`、`AppFlowy-IO/AppFlowy` | **AGPL-3.0** | ❌ 否 | 只可远程使用，代码进闭源产品即触发网络条款 |
| SQLite 访问 | `rusqlite/rusqlite`（+ WAL） | MIT | ✅ 是 | 同步 API 简单可控；`sqlx` 亦可但编译期宏负担更重 |
| 迁移 | `rust-db/refinery` | MIT | ✅ 是 | 或 `sqlx migrate`；迁移文件必须进 manifest |
| 一致性快照 | SQLite 官方 Online Backup API / `VACUUM INTO` | 公有领域（SQLite 本身） | ✅ 是 | 官方文档明确 `VACUUM INTO` 产出 live 库的一致副本[7] |
| 打包加密 | `str4d/rage`（Rust）或 `FiloSottile/age` | Apache-2.0 / BSD-3-Clause | ✅ 是 | 借 age 的「口令→身份→流加密」格式；只加密 zip 内容流 |
| WebDAV 客户端 | `seanmonstar/reqwest` 手写 PUT | Apache-2.0 | ✅ 是 | 不引 dav 库：只用 PUT/GET/PROPFIND 三个动词，引库反而踩兼容坑 |
| WebDAV 参照实现 | `rclone/rclone` | MIT | ⚠️ 只读 `backend/webdav` | 借它针对各家服务的 `vendor` 兼容开关清单 |
| 快照/manifest 设计 | `restic`、`kopia`、`borgbackup` | BSD-2 / Apache-2.0 / 各自（**borg 为 NOASSERTION，需核实**） | ❌ 否，仅读设计 | 借「manifest 自描述 + 内容寻址」思想，不引仓库格式 |
| dmg 打包 | `tauri-apps/tauri` bundler → `create-dmg/create-dmg` | MIT | ✅ 是 | Tauri 内置 dmg 够用；要更好看再用 create-dmg 后处理 |
| 签名公证 | `xcrun notarytool` + `stapler` | Apple 工具链 | ✅ 是 | `gon` **已归档（2023-10-31）**，不进新 CI[10] |
| 日志/错误/通知/自启 | `tracing`、`anyhow`+`thiserror`、`tauri-plugin-notification`、`tauri-plugin-autostart` | MIT / Apache-2.0 | ✅ 是 | autostart 在移动端不支持，仅 Mac 用[4] |
| 文件监听 | `notify-rs/notify` | **无 License 字段（需核实）** | ⚠️ 核实后再引 | 收件目录变化时刷 UI；若 License 不确认则用 `FSEvents` 直调 |
| 后期原生（跨平台） | LocalSend / Tauri Mobile | Apache-2.0 | ⚠️ 分阶段 | P1 复前端，P2 补原生能力 |
| 后期原生（参照） | `KDE/kdeconnect-android` | GPL-2.0 | ❌ 否 | 只看它如何处理 LAN 设备信任与后台保活；iOS 无官方客户端 |
| 后期原生（参照） | `bitfireAT/davx5-ose` | GPL-3.0 | ❌ 否 | 它做 CalDAV/CardDAV **不是文件**，仅参考其 WebDAV 认证与后台同步实现 |

## 一、桌面壳与菜单栏：Tauri 2 是唯一自洽选项，Electron 与 SwiftUI 都被硬约束排除

**Tauri 2 的胜出不是因为体积，而是因为「单进程内嵌 axum」这条约束只有它能自然满足。** `tauri-apps/tauri` 是 Rust 主体（Apache-2.0 / MIT 双许可，本次实取 113,259★，最后推送 2026-11-27，仍在活跃提交）。它的 Rust 侧 `run()` 之前可以先 `tokio::spawn` 起 axum 监听 `127.0.0.1` 与局域网地址，WebSocket 广播通道用 `tokio::sync::broadcast` 与前端 `invoke` 共享同一个 `AppState`——HTTP 服务、SQLite 连接、Tauri 窗口在**同一个进程、同一个 tokio runtime** 里，这正好命中「单进程内嵌」的硬约束。Electron 要达成同样效果得再起一个 Node 子进程跑 Express，SwiftUI 则要把 axum 换成 SwiftNIO 并重写全部网络层，两者都违背「Rust + Web 前端」的收敛结论。

**菜单栏的正确实现是 `tray-icon` + 一个 `WebviewWindow`，而不是模仿 xbar/Swift Bar。** `tauri-apps/plugins-workspace`（Apache-2.0，最后推送 2026-11-27）的官方插件矩阵显示：`notification`、`autostart`、`dialog`、`updater`、`single-instance`、`sql`、`upload`、`localhost`、`window-state`、`positioner` 都是一等公民[4]。菜单壳的落地形态建议固定为：**菜单栏图标常驻 + 点击弹出一个 420×620 的无边框窗口，同时允许「打开主窗口」拆成独立可调整大小的窗口**。前者的好处是零 Dock 图标、符合 Mac 工具型 App 惯例；坑是 macOS 上 `TrayIcon` 的 click 事件与窗口定位必须自己算 `rect`，且 **菜单栏 App 需要 `Info.plist` 里 `LSUIElement=1`**，否则 Dock 会多一个图标、Command+Tab 也会出现，这与「菜单栏 App」的预期不符。

**xbar / Swift Bar 一类插件型菜单栏工具不是「实现参考」，而是「反面边界」。** 它们的模型是「跑一个脚本、把 stdout 渲染成菜单」，没有常驻窗口、没有内嵌服务、状态全靠进程重跑。本项目六项功能里五项需要长连接与本地库，套用这个模型会退化成轮询。真正值得从它们身上拿的只有一个交互细节：**菜单栏文案即状态摘要**（例如「☀️ 18° · 待办 3 · 备份 2 天前」），一屏内交代系统是否健康。

**落地建议（四条）**

1. `Cargo.toml` 里把 `tauri = { version = "2", features = ["tray-icon"] }` 与 axum 放同一 crate，禁止拆成两个二进制；启动顺序固定为「迁移 SQLite → 起 axum（绑定 `0.0.0.0:8787`，同时显式监听 LAN IP）→ 建 tray → 跑 Tauri」。
2. 前端一套代码两个入口：`index.html`（主窗口）与 `popup.html`（菜单栏弹出），共用 `api.ts` / `ws.ts`。路由用 hash 而非 History API，避免 Tauri 自定义协议下深链 404。
3. `LSUIElement=1` + `activationPolicy` 在「打开主窗口」时切为 `Regular`、关闭时切回 `Accessory`，这是菜单栏 App 与窗口 App 共存的标准做法；不切会导致主窗口无法获得键盘焦点。
4. 只把 `localhost`、`notification`、`autostart`、`updater`、`dialog`、`sql`（或直接用 rusqlite）六个插件进依赖树。`window-state`、`positioner`、`single-instance` 是 Mac-only 且移动端明确不支持[4]，若 P1 要走 Tauri Mobile，现在就别在共享 crate 里调用它们，改用 `#[cfg(desktop)]` 隔离。

## 二、内嵌 HTTP/WebSocket 与协议：axum 单进程，协议自定但字段对齐 LocalSend v2.2

**axum 是唯一与「同进程共享 SQLite 连接池」天然契合的选择。** `tokio-rs/axum`（MIT，最后推送 2026-11-27）的 `Router` 直接吃 `Arc<AppState>`，handle 签名里 `State<Arc<AppState>>` 就能拿到 `rusqlite::Connection`（用 `Mutex` 或 `r2d2` 包）与 `tokio::sync::broadcast::Sender<Event>`。对照 `actix-web`（Apache-2.0）它的 actor 模型在这里是负担，对照 `warp`（MIT，最后推送 2026-11-16）它的 filter 组合子在六条路由的规模下收益为负。**结论：axum + tokio，不引入 actix，不引入 warp。**

**WebSocket 只做一件事：把 Mac 的广播推给所有已连接页面。** 端点建议 `GET /ws?client_id=<uuid>`，服务端维护 `HashMap<ClientId, mpsc::Sender<Message>>`；上行只接受三种帧（`chat.send`、`todo.mutate`、`pong`），下行四种（`chat.new`、`todo.changed`、`presence`、`system`）。心跳用「服务端每 25s 发 ping、客户端 60s 没收到任何帧即重连」的宽松策略——局域网 RTT 亚毫秒，心跳的目的是发现网线拔出而非保活。重连用指数退避 + 全抖动（1s→2s→4s→…→上限 30s），重连后**必须补一次 `GET /api/since?after_seq=<n>` 拉漏掉的帧**，因为本方案不做离线投递队列，WS 断连期间的消息只能靠 seq 回补，这是硬约束下的正确取舍。

**LocalSend Protocol v2.2 值得逐字读，但只借三样东西。** 协议文档明确：默认 multicast 组 `224.0.0.0/24`（原因写得很实在——部分 Android 设备拒绝其他组播段）、UDP 与 HTTP 端口同为 **53317**、fingerprint 在加密模式下是**证书的 SHA-256**、非加密模式下是随机串；announce 报文字段为 `alias / version / deviceModel / deviceType / fingerprint / port / protocol / download / announce`[8]。借的是：① fingerprint 这个「不依赖账号的设备身份」概念，本项目直接拿它当配对 token 的派生源；② 「协议只需一方起 HTTP 服务」的降级哲学，正好对应「Mac 是唯一 hub」；③ 报文里的 `download` 标志位思路——把「本端是否提供下载」做成显式能力位。**不借**的是它的 multicast 双向发现与逐设备 TLS 握手：本产品手机端是浏览器，跑不了组播也做不了自定义 TLS 校验，统一走「Mac 单播周期公告 + 二维码/手输 IP 兜底 + 局域网内明文 HTTP」更可控。

**端口与绑定必须显式，不能交给系统随机。** 建议 `8787`（用户可改），绑定顺序：`0.0.0.0:8787`（LAN）+ 显式 log 出 `http://<lan-ip>:8787`。**同时必须做两道收敛**：一是启动时扫 `if_addrs` 只把私网段地址（192.168/172.16/10/169.254）写进公告与二维码，**绝不把公网 IP 或 VPN 段地址塞进二维码**；二是加一层 `only_lan` 中间件，校验 `peer_addr()` 是否属于私网/回环，非私网直接 403——这是「零公网入站」在代码层的兑现，而非仅靠路由器。

**落地建议（四条）**

1. 路由面最小集：`GET /api/info`、`GET /ws`、`POST /api/chat`、`GET /api/messages?after_seq=`、`POST /api/upload/init|chunk|complete`、`GET /api/files`、`GET /api/files/{id}/download`、`GET /api/todos`（+`POST`/`PATCH`/`DELETE`）、`GET /api/almanac/{date}`、`GET /api/weather`、`POST /api/backup/trigger`、`GET /api/backup/status`。十二个端点覆盖六项功能，不要再加。
2. `AppState` 里所有可变状态用 `Arc<Mutex<…>>` 或 `tokio::sync::RwLock`，**禁止在 axum handler 里直接开新 SQLite 连接**——WAL 下多连接可读，但写锁竞争会制造难查的 `SQLITE_BUSY`。
3. 每个响应统一 `{ "ok": bool, "data": …, "error": { "code": "…", "message": "…" } }`，错误码用字符串枚举（`LAN_ONLY`、`PAIR_REQUIRED`、`CHECKSUM_MISMATCH`、`QUOTA_EXCEEDED`），前端只按 code 分支。
4. 局域网明文 HTTP 是**已知且接受的**风险（用户全家可见聊天与文件），但要在「设置」页显式写明，并把配对 token 作为 `Authorization: Bearer` 的弱防护；**不要**为了「看起来安全」去自签 TLS——浏览器会拦自签证书，用户会点「继续访问」，实际安全性为零，纯增复杂度。

## 三、设备发现与配对：mDNS 只在 Mac 侧跑，浏览器端用二维码 + 手输 IP 兜底

**浏览器不能发 mDNS，这是整章的设计前提，不是可选项。** Web 页面拿不到组播 socket，`fetch('http://x.local')` 在部分浏览器/系统组合上能侥幸解析（依赖系统 resolver），在 Android Chrome 与多数企业网络下不可靠。因此分工必须是：**Mac 用 `mdns-sd` 广播 `_workbench._tcp.local`，同时面板上永远给出一个二维码与一个可复制的 `http://<ip>:8787/?t=<token>`**；手机浏览器只需扫码或手输，进入后把 token 存 `localStorage`，此后 reload 不再需要重新配对。**任何把「手机自动发现 Mac」当作主路径的设计都会在某个用户的路由器上失效**——LocalSend 之所以同时实现 UDP multicast 与 HTTP legacy 两种发现，正是因为「电脑网络可能很复杂，不能假设每种方法都可用」[8]。

**Rust 侧首选 `keepsimple1/mdns-sd`（Apache-2.0，最后推送 2026-11-27，纯 Rust，活跃）。** 它的 `ServiceInfo` 注册 API 在 macOS 上走系统 `dnssd` 框架，`.local` 命名冲突由系统仲裁，比自己实现 mDNS 响应器可靠。`libmdns` 是纯 Rust 实现、无系统依赖，但维护节奏慢于前者，作为交叉编译备选。**Go 侧的 `grandcat/zeroconf`（本次实取最后推送 2023-12-07，且 License 为 NOASSERTION）不引入**——既不是 Rust，License 也不清晰。**Apple Bonjour 系统框架**在 macOS 上免费可用，若 `mdns-sd` 出现签名/沙箱问题，退路是直接用 `dns_sd.h` 的 `DNSServiceRegister` 写 30 行 FFI。

**配对 token 的作用是「防止同网段陌生人乱入」，不是鉴权。** 建议：首次启动生成 32 字节随机 → base32 显示为 8 组 4 字符（人可手抄）；二维码内容是完整 URL 带 `t=<token>`；手机首次带 token 访问 `GET /api/info` 时，Mac 把 `client_id` 与该 token 绑定并签发一个长期 cookie（`HttpOnly`、SameSite=Lax）；**未带 token 的请求只能拿到 401 + 一个「去 Mac 屏幕上读数」的提示页**。提供「重置配对」按钮，重置后所有已连页面立即被踢（WS 广播 `system.pairing_reset`）。这个设计把「局域网内明文」的暴露面从「任何人」缩到「看过你屏幕的人」，与产品定位相称。

**`.local` 命名与 DHCP 保留要给一句话建议，不要给操作手册。** 建议用户在路由器给 Mac 做 DHCP 静态保留，这样 IP 稳定、二维码不必每次重打；若用户不愿设置，则二维码里改用 `<hostname>.local`，并接受首次解析可能慢 1–2 秒。**不要**在文档里推荐用户改 DNS 或装 dnsmasq，那已经越出「单交付物」的边界。

**落地建议（四条）**

1. `mdns-sd` 注册失败（端口占用、网络接口变化、VPN 抢占）**不得阻断启动**：公告是增强功能，二维码是主路径。把注册结果写进日志与设置页状态行。
2. 监听网络变化（`notify` 不适合此事，用 `system-configuration` 或定时 5s 扫 `if_addrs`），IP 变了立刻重生成二维码并 WS 广播 `system.lan_changed`，避免用户对着旧二维码发呆。
3. 二维码 crate 用 `qrcode`（`kennytm/qrcode-rust`，MIT）渲染成 PNG 交给前端，或前端用 `qrcode` npm 包直接画 canvas——**后者更省事**，因为前端已经在跑，不必让 Rust 产出图片。仓库归属本次未从一手源确认，标注 **需核实**。
4. token 与 `client_id` 映射存 SQLite（不存内存），重启后已配对设备不必重新扫码；「已配对设备」列表在设置页可见可踢。

## 四、聊天：不做离线队列，就用 seq 把「没收到」变成「看得见」

**硬约束「不做离线投递队列」把设计空间收窄到一条清晰路径：WS 实时推 + seq 断线回补 + SQLite 全量留档。** `messages` 表的最小设计：

```sql
CREATE TABLE messages (
  id          TEXT PRIMARY KEY,          -- 客户端生成 uuid v4，用于幂等去重
  seq         INTEGER NOT NULL,          -- 服务端单调自增，全局唯一序
  client_id   TEXT NOT NULL,             -- 发送方，来自配对时的 client_id
  nickname    TEXT NOT NULL,             -- 冗余快照，避免改名后历史漂移
  body        TEXT NOT NULL,
  kind        TEXT NOT NULL DEFAULT 'text',  -- text | file_ref | system
  file_id     TEXT,                      -- kind='file_ref' 时指向 files.id
  created_at  INTEGER NOT NULL,          -- 服务端 unix ms，不采信客户端时间
  client_nonce TEXT                      -- 与 id 配合做双保险幂等
);
CREATE UNIQUE INDEX idx_msg_seq ON messages(seq);
CREATE UNIQUE INDEX idx_msg_idem ON messages(client_id, client_nonce);
CREATE INDEX idx_msg_created ON messages(created_at DESC);
```

**三条不可动摇的不变量。** ① `seq` 由服务端单写，客户端只消费者，用它当唯一排序键，**永远不要用 `created_at` 排序**——多端时钟不一致会制造「消息穿越」；② 幂等键是 `(client_id, client_nonce)`，手机弱网重发同一条不会变两条，插入走 `INSERT … ON CONFLICT DO NOTHING` 并回读已有行，让发送方拿到的 `seq` 与首次一致；③ 服务端广播失败（某个 WS 对端写缓冲满）**直接丢弃该对端不重试**，因为离线回补由 `after_seq` 负责，重试只会制造乱序。

**Matrix/Synapse、Rocket.Chat、Zulip 只能借概念，一行业务代码都不要引入。** Synapse 是 AGPL 且是完整联邦服务端，Zulip 是 Apache-2.0 但其流/主题模型对「一家人一个频道」是过度设计，Rocket.Chat 是 MIT 但同样带完整账号体系——三者都直接违反「不做账号体系」。值得借的只有两条业界共识：**事件 ID 幂等**（Matrix 的 `event_id` 思路）与 **stream ordering**（Zulip 的 `max_message_id` 游标思路，正好对应本方案的 `after_seq`）。

**心跳与重连的参照实现看 LocalSend 的文本消息通道与 `tokio-tungstenite` 的 example 即可。** `snapview/tokio-tungstenite`（MIT，最后推送 2026-10-24）的 `autobahn-server` / `echo-server` 示例覆盖了 ping/pong 与 close 帧处理；浏览器侧不需要任何库，`WebSocket` 原生 API 足够，但**必须实现 `visibilitychange` 时主动 close、回到前台立即重连**，否则 iOS Safari 会留下半死连接占着服务端槽位。

**落地建议（四条）**

1. 广播通道容量给足（`broadcast::channel(1024)`），慢消费者用 `try_recv` 丢弃最旧，触发一次 `system.resync_required` 让前端自己按 `after_seq` 补齐，不要在服务端攒队列。
2. 单条消息体上限 8KB，超出拒绝（长内容走文件快传）。这防止有人把整本书粘进聊天把 WS 与 SQLite 一起撑大。
3. 消息列表按 `seq` 游标分页（`GET /api/messages?before_seq=`），首屏 50 条，向上滚动加载；**不要 `OFFSET` 分页**，数据量大后会线性变慢。
4. 「已读」本期只做本地（前端记录自己的 `last_seen_seq`），不做多端已读同步——它需要一个 per-user 状态表与额外广播，收益不抵复杂度；在设置页明说这是已知简化。

## 五、文件快传：分块 + 断点续传 + SHA-256，协议照 tus 抄，服务端自己写

**tus 的协议语义值得逐字照抄，但 tusd 这个 Go 服务端不引入。** `tus/tusd`（MIT，最后推送 2026-11-26）与 `tus/tus-js-client`（MIT，最后推送 2026-11-27）定义了一套已经被无数实现验证的可恢复上传语义：`POST /api/upload/init` 返回 201 + `Location: /api/uploads/{id}`，响应头带 `Upload-Offset: 0` 与 `Upload-Length: <total>`；客户端 `PATCH` 带 `Upload-Offset: <n>` 与 `Content-Type: application/offset+octet-stream`，服务端回 `204 + Upload-Offset: <n+len>`；客户端随时 `HEAD` 问进度。**这套语义的價值在于「offset 由服务端权威给出」**——断点续传的唯一真相源在 Mac 上，手机刷新页面后问一句就知道从哪块继续，不需要客户端猜。

**但要为 tus 做三处裁剪，否则会引入用不上的复杂度。** ① 不实现 `Creation-Defer-Length` 与 `Upload-Concat`（流式未知长度与分片合并，本场景用不到）；② 不实现 tus 的 `Expiration` 自动清理改为显式「取消上传」按钮 + 启动时清理超过 24h 的 `.partial`；③ **不引入 tus-js-client**，它的包体与抽象对「一个页面三个函数」来说是负担，直接用 `fetch` + `ReadableStream` 切片发 `PATCH`，约 60 行即可。判断结论：**借协议，不借实现**。

**分块大小与校验策略要一次定死。** 块大小 **4 MiB**（局域网下吞吐与重试粒度的最好平衡；太小则请求数暴涨，太大则断线重传代价高）。服务端每收到一块立即 `write_all` + `sync_data` 到 `~/Workbench/Files/.partial/{upload_id}`，并把已确认字节数落进 `uploads` 表（`id, filename, total_size, received, sha256_hex, state, created_at`）——**`received` 必须落库而非只存内存**，这是「Mac 重启后还能续」的关键。全部块到齐后：流式重算整文件 SHA-256（用 `sha2` 的 `Sha256` 增量 `update`，4 MiB 一块喂进去，不二次全读亦可，但重读一遍换来的是「校验的是磁盘上的真实字节」而非「校验的是网络字节」，值得），与客户端在 init 时报的 `sha256` 比对；不一致则**保留 `.partial` 不删**、返回 `CHECKSUM_MISMATCH`，让用户可以重试。

**LocalSend 在这里的正确定位是「验收对照物」而非依赖。** 它的文件传输把文件分块发送以便网络波动后恢复[11]，行为上可作为端到端正确性基线：同一个文件用 LocalSend 传一次、用本 App 传一次，比较 SHA-256 与耗时。**不要**把 LocalSend 的 Dart 代码或 `server/` 里的文件处理逻辑复制进项目——它的分块协议与 tus 不兼容，两套并存只会加倍维护面。

**Syncthing（MPL-2.0，90,909★）只看两样东西，然后明确关掉念头。** 值得看的是它的**块级哈希与版本策略**（如何把文件切成块、如何用哈希去重、冲突文件怎么命名）；必须关掉的念头是「引入 Syncthing 做同步」——它违反「不做自动同步」的硬约束，且其持续双向同步模型与「收件目录 + 手动」的产品语义根本冲突。`croc`（MIT）/ `magic-wormhole`（MIT）/ `wormhole-william` 同理：借它们的**校验与中继降级思路**（croc 的本地发现 + 密码学配对体验是最好的参考），不引代码。

**落地建议（四条）**

1. `uploads` 表与 `.partial/` 目录必须同生共死：启动扫描 `.partial/`，与表里 `state='active'` 的对账，孤儿文件进「未完成上传」面板让用户决定删除或续传。
2. 文件名一律**消毒后再落盘**：剥离路径分隔符、拒绝 `..`、长度截到 200 字节、冲突时追加 `_1`/`_2` 而非覆盖。这是本模块唯一的远程代码执行面。
3. 收件完成 → `tauri-plugin-notification` 发系统通知（标题「收到文件」，正文文件名 + 大小，点击打开 `~/Workbench/Files`）+ WS 广播 `file.new`，面板即时出现。
4. Mac → 手机下载走 `GET /api/files/{id}/download`，支持 `Range`（手机浏览器断网续下会用到）；**列表接口只返回元数据**，别把文件塞进 JSON。

## 六、天气：Open-Meteo 是合规且省事的唯一选择，但署名与降级必须做对

**Open-Meteo 的授权结构要分清两层，很多团队在这里踩坑。** 官方仓库 `open-meteo/open-meteo` 的**服务端代码是 AGPLv3**[12]，但本产品**不部署它的服务端、不修改它的代码**，只是 HTTP GET 它的公开 API，因此 AGPL 不触发。真正约束本产品的是**数据许可**：官方 README 写明 API 免费用于**非商用**、无需 API key、支持 CORS，数据采用 **CC BY 4.0**，并要求**在数据展示的相邻位置放置署名链接**[12]。

**「个人工作台」自用属于非商用，但这是一条需要用户自己确认的线。** 若用户日后把它拿去商业分发，就必须联系 Open-Meteo 谈商用授权——设置页里应当有一行提示写明这件事，而不是替用户假设。署名不要省：天气卡片角落放一个小字「数据来源 Open-Meteo」（链接 `https://open-meteo.com/`），这既是合规要求，也是唯一成本。

**缓存与降级的交互比数据源更重要。** 30 分钟缓存的实现要点：key 用「经纬度四舍五入到 2 位 + 时区」而非用城市名（避免同名城市），value 连同时戳一起存 `weather_cache` 表（或单文件 JSON，量极小）。**断网或请求失败时绝不清空旧数据**，而是继续展示并在卡片上显示「上次更新于 10:24（3 小时前）」，超过 24 小时则把整卡置灰并标注「数据可能已过期」。这个交互模式正是 Glance / Homepage 一类面板项目的共同做法——**陈旧但可见的数据比一个转圈或空白有用得多**，这一点比抄它们的 CSS 更值得学。这两个项目的具体 License 本次未能从一手源确认，标注 **需核实**，因此定位为「看截图学交互」，不 clone 进参考目录。

**位置来源要给用户三个档，且默认最保守。** ① 手动填经纬度/城市（默认，零权限）；② macOS `CoreLocation` 授权后自动（需额外的 `NSLocationUsageDescription`，会增加公证审核的隐私说明负担）；③ 跟随当前网络的大致位置（精度差但无权限）。**本期建议只实现①**，`wttr.in` 作为可选备用源（它同样无需 key，但结构化程度与稳定性弱于 Open-Meteo，且官方未承诺 SLA，标注 **需核实**），仅在 Open-Meteo 连续失败时降级调用。

**落地建议（四条）**

1. 请求固定参数集：`current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m` + `daily=temperature_2m_max,temperature_2m_min,weather_code` + `timezone=auto`，一次拿齐，不要多次往返。
2. WMO `weather_code` → 中文文案与图标的映射表自己写（约 30 条），别引天气图标库；图标用 SF Symbols 或内联 SVG，避免为了 20 个图标拖进一个几 MB 的依赖。
3. 出站请求必须设超时（8s）与 `User-Agent: WorkbenchMac/1.0`，失败计入 `weather_meta.consecutive_failures`，连续 3 次后把刷新间隔退避到 2 小时，别在断网时每 30 分钟打一次空气。
4. 缓存命中与网络命中在 UI 上要有区分（一个小圆点或不同字重），用户需要知道「这个数字是刚才的还是三小时前的」。

## 七、黄历宜忌：MIT 库在构建期预生成 JSON，GPL 库只用于交叉验证

**这是全清单 License 风险最高的一章，先把结论摆在最前面。** 本次通过 GitHub API 实取的事实：

| 项目 | 语言 | License | 最后推送 | 结论 |
|---|---|---|---|---|
| `6tail/lunar-python` | Python | **MIT** | 2026-11-05（702★） | ✅ **首选**，构建期调用 |
| `6tail/lunar-javascript` | JavaScript | **MIT** | 2026-11-05（1,763★） | ✅ 可用（若想在前端算） |
| `6tail/lunar-typescript` | TypeScript | **MIT** | 2026-11-06（378★） | ✅ 可用 |
| `6tail/lunar-java` | Java | **MIT** | 2026-11-05（984★） | ✅ 后期 Android 可用 |
| `6tail/lunar-csharp` | C# | **MIT** | 2026-11-06（321★） | ✅ 后期 MAUI 备选 |
| `6tail/lunar-go` | Go | **MIT** | 2026-11-06（349★） | ✅ 可用 |
| `6tail/tyme4ts` | TypeScript | **MIT** | 2026-11-10（528★） | ✅ Lunar 的升级版，⭐推荐评估 |
| `yuangu/sxtwl_cpp` | C++ | **BSD-3-Clause** | — | ⚠️ 可用但非必要 |
| `skydancep/sxtwl` 等封装 | C++ / Python | **无 License 字段** | — | ❌ 排除：无许可即保留所有权利 |
| `cnlunar` / `pyLunarCalendar` | Python | **GPL-3.0** | — | ❌ **排除**：与闭源 dmg 冲突 |

6tail 全家桶的功能覆盖度直接命中需求：官方描述包含「农历（阴历、老黄历）……每日宜忌、吉神宜趋凶煞宜忌、吉神（喜神/福神/财神/阳贵神/阴贵神）方位、胎神方位、冲煞、纳音、星宿、建除……」。**这已经超出本产品需要的字段**，说明不需要再去找第二個数据源。

**「预生成 1901–2100 静态 JSON」的依据有三条，都不是拍脑袋。** ① **离线是硬需求**（产品要求黄历离线查表），而 6tail 库要带一整套 Python/JS 运行时与节气/合朔算法，塞进 Tauri 会显著增大体积且引入运行时依赖；② **计算量是一次性的**：200 年 × 365.25 天 ≈ 73,050 天，每条记录约 200 字节（干支、宜忌数组、冲煞、值神、星宿、胎神、吉神方位），总量约 **14–18 MB 未压缩，gzip 后约 3–4 MB**，塞进 App 资源或首启生成一次都完全可接受；③ **License 面被彻底切断**：构建期用 MIT 库生成**事实性数据**（干支、节气时刻宜忌条文属于历法事实与公有领域古籍内容），运行时二进制里**不含任何 GPL 代码**，闭源分发无传染风险。

**但有一条必须写进施工说明的合规细节：生成脚本不能进最终仓库的构建链，或者必须显式声明。** 最稳的做法是：在 `refs/lunar-python` 里跑一次性脚本产出 `almanac_1901_2100.json`（附带生成日期、库版本、License 声明三行 meta），把 JSON 提交进主仓库 `resources/`，**主仓库的 `Cargo.toml` 与 CI 里不出现任何 Python 依赖**。这样审计时一眼可证「运行时无 GPL/MIT 代码参与」。

**交叉验证是必需的，因为各家宜忌算法并不一致。** 黄历宜忌本身来自《协纪辨方书》一系的择日术，不同实现对「建除十二神」「值神」「神煞」的取舍不同，同一天在不同库里出现宜忌差异是常态。建议：**以 `lunar-python` 为准生成，用 `cnlunar` 抽样比对 100 天**，把不一致的日期记录进 `almanac_divergence.md` 随包分发（或在设置页一行小字「宜忌源自 6tail Lunar，不同历法流派可能有出入」）。这既诚实，也避免用户拿另一本黄历App对比后认为本产品算错了。

**`tyme4ts` 值得单独评估一次。** 它是同作者的 MIT 库，官方描述为「Lunar 的升级版，拥有更优的设计和扩展性」，且支持藏历、回历、月相。**如果**它的宜忌字段与 Lunar 一致（**需核实**，读它的 `LunarDay` 类定义即可确认），直接用它生成更好，因为扩展性更好、维护更活跃（2026-11-10）。决策成本只有半小时，值得在动手前做。

**落地建议（四条）**

1. 生成脚本放 `tools/gen_almanac.py`，**不进 `Cargo.toml`、不进 CI**；在 `resources/almanac.meta.json` 里记录 `{"generator":"6tail/lunar-python","version":"<实填>","license":"MIT","range":"1901-01-01..2100-12-31","generated_at":"<ISO>"}`。
2. JSON 结构按「年分片」（`almanac/2026.json`），首启只解压/加载当前年份，避免一次性解析 18 MB。SQLite 里放一张 `almanac_day(date TEXT PRIMARY KEY, payload TEXT)` 也一样，二选一，别双写。
3. 时区必须显式按 `Asia/Shanghai` 处理：**黄历以北京时间 23:00 换日为界，不是本地午夜**。用户在拉萨（UTC+8 但日出晚）看到的「今天」必须与全国黄历一致，不能用设备本地时区的日界。这是最容易出隐性 bug 的地方。
4. 面板文案要留「娱乐参考」的定位空间，不要写成断言式（「今日宜动土」→「宜：动土 · 修造」），并在关于页注明历法来源与流派差异。

## 八、待办事项：借数据模型，不借服务端，SQLite 一张表撑起六项功能里最简单的一项

**待办是本产品最不需要开源依赖的模块，但最需要从开源项目里偷数据模型。** 结论先给：`gothenburgbitchfactory/taskwarrior`（本次实取 **MIT**，C++，最后推送 2026-11-26）的**时间语义**值得照抄——它把「创建时间 / 修改时间 / 完成时间 / 起始时间 / 截止时间」分开建模，且用 `status` 枚举（`pending`/`completed`/`deleted`/`waiting`）而非布尔 `done`，这让「软删除可恢复」与「等待中」两种状态不需要加字段。它的 CLI 与 hooks 体系**不要引入**。

**明确排除的两个是 AGPL 项目。** `go-vikunja/vikunja`（本次实取 **AGPL-3.0**，Go，最后推送 2026-11-27）与 `AppFlowy-IO/AppFlowy`（本次实取 **AGPL-3.0**，Dart，最后推送 2026-11-15）都是完整的服务端+客户端产品。AGPL 的额外杀伤力在于**网络条款**：即便不修改代码，只要把它的服务暴露给用户使用就触发源码提供义务；把它的代码编进闭源 dmg 更不用说。**结论：只远程试用它们的交互，不 clone 进 `refs/`。** `mattermost/focalboard` 本次因仓库重定向未能取到元数据（**需核实**），但它已实质放缓开发，社区共识是仅作参考；`johannesjo/super-productivity` 同样因重定向未取到 License（**需核实**），它的交互密度与「今日聚焦」设计值得看，但代码不引。

**最小表设计（一张主表 + 一张标签表足够）：**

```sql
CREATE TABLE todos (
  id          TEXT PRIMARY KEY,          -- UUID，多端合并不会撞
  title       TEXT NOT NULL,
  note        TEXT NOT NULL DEFAULT '',
  status      TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','waiting','completed','deleted')),
  priority    INTEGER NOT NULL DEFAULT 0, -- -1 低 / 0 中 / 1 高
  due_at      INTEGER,                    -- unix ms, 可空
  start_at    INTEGER,
  completed_at INTEGER,
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,           -- 每次写必更，冲突时的裁决依据
  origin      TEXT NOT NULL DEFAULT 'mac', -- 来自哪个端，便于排查
  version     INTEGER NOT NULL DEFAULT 1   -- 乐观锁，见下
);
CREATE INDEX idx_todo_status_due ON todos(status, due_at);
CREATE TABLE todo_tags (todo_id TEXT NOT NULL, tag TEXT NOT NULL, PRIMARY KEY(todo_id, tag));

CREATE TABLE todo_outbox (          -- 本端的待广播事件，用于 WS 断线时补推
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  todo_id TEXT NOT NULL, op TEXT NOT NULL, at INTEGER NOT NULL
);
```

**多端并发冲突的裁决规则要简单到能一句话说完：`updated_at` 后者胜，`version` 用于检测。** 手机改了标题、Mac 同时改了截止日，两边都会带着自己读到的 `version` 提交；服务端 `UPDATE … WHERE id=? AND version=?`，影响行数为 0 说明有人先改了，此时**返回 409 + 服务器当前版本**，前端弹「这条在另一端刚被修改，是否覆盖？」并给出 diff。**不要引入 CRDT / 自动合并**——待办字段少、冲突频率低，一套乐观锁 + 人工裁决的代码量是 CRDT 的十分之一，行为还可预测。

**广播路径与聊天共用同一条 WS，但事件要能自描述。** `todo.changed` 帧带 `{ todo_id, op: 'create'|'update'|'delete', version, updated_at, origin }`，**只带 ID 不带全量实体**——接收方按 ID 拉 `GET /api/todos?since=`，避免大 payload 与部分更新语义不一致。前端收到自己 `origin` 的事件要忽略（回显由本地乐观更新负责），否则会出现输入框跳动。

**落地建议（四条）**

1. 「删除」一律走 `status='deleted'` 软删除，面板默认过滤；提供「已删除」抽屉与 30 天后物理清理任务。局域网多端场景下硬删除会制造「另一端的幽灵条目」。
2. 排序规则固定为「未完成按 (优先级 DESC, 截止日 ASC, 创建时间 ASC)，已完成按完成时间 DESC 置底」，**不要提供自由拖拽排序**——它需要维护一个 `position` 浮点字段与多端重排协议，成本陡增。
3. 由于本期不做推送，「到期提醒」只在 Mac 端 App 前台时检查并弹系统通知；设置页须写明「手机端不会提醒」。这是硬约束（不做账号体系、不做推送）下的必然缺失，不要用轮询去假装有。
4. `todo.txt` 格式作为**导出格式**支持（一行一条，纯文本可搬走），呼应「所有格式可搬走」的硬约束；导入不承诺，避免状态语义映射的坑。

## 九、手动备份与坚果云 WebDAV：三个请求、只写不覆盖、GET 回执校验

**这一章的核心论断是：备份方案的形态是由坚果云的配额与语义决定的，不是由备份工具的偏好决定的。** 坚果云官方帮助中心明确三条硬限制[9]：单文件上传上限 **500MB**（与网页端一致，私有云可调）；**免费版每 30 分钟不超过 600 次请求，付费版 1500 次**；**单次请求返回的文件+文件夹条目上限 750 个**（支持分多页加载）。另外**必须使用「应用密码」**，在坚果云账号安全里生成，第三方应用填「服务器地址 + 账号 + 应用密码」。

![坚果云配额 vs 本方案实际用量](figures/fig_webdav_quota.png)

*图 2：三条硬限制与本方案单次备份实际请求量的量级对比（对数刻度）。数据来源：坚果云官方帮助中心 WebDAV 说明[9]；「本方案用量」为按手动触发、zip 约 80MB 估算，上线前必须实测校准。*

**restic / Kopia / Borg 的仓库模型在这三条限制下不成立，这是排除理由而非偏好。** restic 的每次备份会把数据切块、PUT 若干 pack 文件、再 PUT/GET snapshot 与 index；一个中等规模目录轻松产生几十到几百次请求，且它需要服务端支持「列出目录、读同名文件、写新文件」的一致性语义与并发安全。坚果云的 600 次/30min 配额意味着**三四次备份就可能撞限**，而 restic 撞限后的重试行为会进一步放大请求数。更关键的是：restic 的仓库假设是「append-only + 可做索引压缩重写」，坚果云并未承诺这些语义，**而「永不覆盖、只写追加」恰好是本产品自己定下的文件名策略**——两套只写追加的模型叠在同一个远端上，只会互相制造孤儿对象。**结论：不引入 restic / Kopia / Duplicati / Borg 的任何运行时代码，只读它们的 manifest 设计。**

![手动备份的九步链路](figures/fig_backup_chain.png)

*图 3：备份链路的信任域划分，只有第 7、8 步出网。数据来源：本报告设计；SQLite 快照语义依据 SQLite 官方文档[7]，WebDAV 配额依据坚果云官方[9]。*

**SQLite 一致性快照用官方给的两种手段，按场景二选一。** SQLite 官方文档说明：Online Backup API 可以把一个库的内容复制进另一个库文件，**增量方式下源库无需在整个复制期间持锁**，只在真正读取的瞬间加锁，因此其他连接可继续工作；完成后的目标是「复制开始那一刻的逐位相同快照」。文档同时明确 **`VACUUM INTO` 是达成同一目的的更现代手段**——把 live 库做一次 vacuum 后的副本写入单独文件[7]。**本方案选 `VACUUM INTO`**：备份产物天然是整理过的、更小的、无空闲页的单文件，正好适合打包上传；`rusqlite` 直接 `conn.execute("VACUUM INTO ?1", [path])` 一行搞定，不需要自己驱动 backup 步骤。**注意 `VACUUM INTO` 要求 SQLite 3.27+ 且目标文件不能已存在**，先删后写、并检查返回。

**打包内容与 manifest 设计（借 restic「自描述快照」的思想，格式自己定）：**

```
workbench-backup-20261127-143022.zip
├── manifest.json          # 版本、时间、主机名、条目清单与哈希、加密标记
├── db/workbench.sqlite    # VACUUM INTO 产物
├── files/                 # ~/Workbench/Files 的快照（排除 .partial/）
├── settings/settings.json # 导出的配置（令牌单独处理，见下）
└── SHA256SUMS             # 各文件哈希，一行一个
```

`manifest.json` 最小字段：`{"format_version":1,"created_at":"…","machine":"…","app_version":"…","db":{"path":"db/workbench.sqlite","sha256":"…","bytes":…},"files":{"count":…,"bytes":…,"sha256":"…"},"encrypted":false,"settings_sha256":"…"}`。**`format_version` 是给三年后的自己留的活路**——恢复时先读版本再决定怎么解。

**加密用 age 格式，且默认关闭。** `str4d/rage`（Apache-2.0，Rust 实现，最后推送 2026-11-24）或 `FiloSottile/age`（BSD-3-Clause，Go 参考实现，最后推送 2026-08-29）都可用；Rust 侧直接用 `rage` 的库 API 对 zip 字节流做口令加密，产出 `.zip.age`。**默认不加密的理由**：用户是自用，加密后一旦忘记口令整份备份不可恢复，且 age 加密会让远端无法做任何增量/去重（本方案本就不用）。设置页给一个明确的开关与二次确认，并把「口令不存本地、丢了就是丢了」写进确认文案。**配对 token 与 WebDAV 应用密码必须从备份中排除或单独加密**——否则一份明文 zip 上传到云盘等于交出局域网入口与云盘写权限，这是本模块最严重的安全风险点。

**WebDAV 客户端用手写 PUT，不引 dav 库。** 理由很直接：本方案只用三个动词——`PROPFIND`（列目录，确认远端已有什么）、`PUT`（写新文件）、`GET`（回读校验）。引入 `dav-server` 一类库会带来一整套 WebDAV 资源模型与 XML 序列化，而坚果云的兼容面（哪些方法可用、PROPFIND 的 Depth 支持、是否返回正确的 ETag）本来就需要自己处理，库的抽象反而挡路。XML 解析用 `serde-xml-rs` 或手写正则提取 `<d:href>`（PROPFIND 响应结构简单，但要防 XML 命名空间前缀差异——**坚果云返回的前缀需实测确认，标注需核实**）。

**「永不覆盖」的实现是文件名带时间戳 + 上传前查重。** 名字固定 `workbench-backup-YYYYMMDD-HHMMSS.zip`（秒级足够，同秒两次备份概率极低且可加毫秒）；上传前先 `PROPFIND` 列目录，若同名已存在则**换名而非覆盖**（追加 `_1`），从根本上排除「写坏唯一副本」的可能。**回执校验用 GET 回读**：PUT 成功后 `GET` 同一个 URL，比对 `Content-Length` 与本地字节数，并可选计算远端字节的 SHA-256（多一次全量下载，流量敏感用户可关）。只信 HTTP 200/201 是不够的——代理与云盘返回 200 但截断/写半截是真实存在过的故障模式。

**「距上次备份 N 天」的状态要落在本地 SQLite，不要从远端推。** `backup_state(id=1, last_success_at, last_attempt_at, last_status, last_artifact_name, last_bytes, last_error)`。面板文案分级：≤1 天绿色「今天已备份」，2–7 天黄色「距上次备份 3 天」，>7 天红色「距上次备份 12 天 · 建议立即备份」。**失败必须显式**：`last_status='failed'` 时红色显示错误码（`WEBDAV_429_QUOTA`、`WEBDAV_413_TOO_LARGE`、`NETWORK`、`DISK_FULL`），不要静默重试——手动触发的语义就是「我点了就是要点出结果」。

**坚果云官方口径已核实的部分（2026-11-27，见本包 `03_坚果云WebDAV接入与备份规格.md`）：** ① 服务器地址固定 `https://dav.jianguoyun.com/dav/`[22][23]；② 账号为注册邮箱、密码必须用「应用密码」，生成路径为网页端「账户信息 → 安全选项 → 第三方应用管理 → 添加应用密码」[9][24]；③ 单文件上传上限 **500MB**[9][24]；④ 免费版 **上传 1GB/月、下载 3GB/月**，耗尽后无法继续同步，付费版流量不限[25][26]；⑤ 免费版 600 次/30min、付费版 1500 次/30min[9]；⑥ 单次请求 750 条目、支持分页[9]；⑦ 短时间高频 PROPFIND 会返回 `503 Service Unavailable`，官方建议停止同步约六小时后再启用[27]；⑧ 重命名已同步目录会被当作删除+重传，对免费版会重复消耗上传流量[27]——这正好支持本方案「只写追加、永不改名、永不覆盖」的文件名策略。

**仍需实测确认的项（明确列出，不要假装知道）：** ① 应用密码是否区分读写权限；② 是否支持 `MKCOL`（本方案不需要建目录，但若用户想分目录就需要）；③ 是否支持 `Range`（断点上传用不到，但回读校验大文件时有价值）；④ `PROPFIND` 的 `Depth: 1` 行为、750 条目上限下的分页方式，以及响应 XML 的命名空间前缀；⑤ 连续 PUT 是否返回 429 / 短时限流；⑥ ETag 是否为内容哈希（决定回执校验能否只比 ETag 而不 GET）；⑦ PUT 一个接近 500MB 的文件时的真实超时与是否需要分卷；⑧ 目标目录路径是否需要在 `/dav/` 后追加子目录。**施工第一步就跑本包的 `jianguoyun_probe.py` 把这八项打一遍，把结果写进 `refs/jianguoyun-probe.md`**，这比读任何文档都可靠。

**落地建议（四条）**

1. 备份全程在 tokio 的 `spawn_blocking` 里跑，UI 立刻返回「进行中」；进度通过 WS 发 `backup.progress{stage, pct}`，八个阶段对应图 3 的九步。
2. 打包前先检查 `~/Workbench/Backups` 剩余空间 > 预估 zip 大小的 2 倍，否则直接失败——在用户机器上把盘写满比备份失败糟得多。
3. 上传用 `reqwest` 设 60s 超时 + 最多 2 次退避重试（仅对 5xx 与网络错，409/413/429 不重试），整体设 30 分钟硬上限。
4. 提供「清理本地 Backups 目录，保留最近 N 份」与「列出远端备份」（PROPFIND + 解析时间戳文件名），但**不提供远端删除**——「永不覆盖、永不删除」是产品承诺，删远端让用户自己去坚果云网页做。

## 十、打包分发（Intel 关键）：CI 标签今天就要改，ad-hoc 与公证两条路分开走

**先说最紧急的一条：`macos-13` 已经不能用了。** GitHub 官方 runner-images 的可用镜像表当前列出的 x64 macOS 标签是 **`macos-15-intel`、`macos-26-intel`、`macos-15-large`、`macos-26-large`**；同时明确公告 **macOS 14 镜像已于 2026-11-02 从 GitHub Actions 退役**（Azure DevOps 侧延到 2026-11-23，且不适用于 Arm64）[1]。网上大量 Tauri/ Electron 教程里写的 `macos-13` 今天跑会直接报「no runner found」。**立即改成 `macos-15-intel`**，这是本次核对中最容易被忽略、又最会当场卡住施工的一条。

**Intel 目标的三行配置：`rustup target add x86_64-apple-darwin` → `tauri build --target x86_64-apple-darwin` → 产物在 `target/x86_64-apple-darwin/release/bundle/dmg/`。** 交叉编译（在 Apple Silicon runner 上编 x86_64）技术上可行——Rust 侧加 target 即可，C 依赖需要 `SDKROOT` 与正确的 `-target` 传参——但**不推荐**：SQLite bundled、ring（若走 rustls）等 C/汇编依赖在交叉编译时经常需要手动指定 `CC`/`AR`，排查成本高于直接用 x64 runner 的那点排队时间。**结论：用 `macos-15-intel` 原生跑 x86_64，不要交叉编译。**

**两条分发路径要明确分叉，不要试图用一套脚本覆盖。**

*路径 A：自用 ad-hoc（零成本，推荐先用这条）*。`codesign --sign -` 做 ad-hoc 签名，或者直接不签名。用户自己装：解压 dmg 拖进 `/Applications`，首次打开会吃 Gatekeeper 的「无法验证开发者」，**必须 `xattr -dr com.apple.quarantine /Applications/Workbench.app`**（或 `sudo spctl --add`）。**关键事实：macOS 15 Sequoia 起，Control+点击打开的绕过方式已被移除**，对未公证的 App 只剩命令行一条路。因此自用路径必须把这条命令写进 README 首屏，否则用户会认为 App 坏了。

*路径 B：分发公证（需要 Apple Developer Program，$99/年）*。流程固定四步：① `codesign --deep --force --options runtime --timestamp --sign "Developer ID Application: …" Workbench.app`（**必须先签内部所有 Framework 与 `Contents/MacOS/` 下的 helper 再签外层**）；② `ditto -c -k --keepParent Workbench.app Workbench.zip`；③ `xcrun notarytool submit Workbench.zip --keychain-profile "notarytool-password" --wait`；④ `xcrun stapler staple Workbench.dmg`。Apple 官方文档明确：`notarytool submit --wait` 会等到公证服务处理完成；为避免在脚本里明文写密码，可以用 keychain 里的条目引用；公证完成后应**用 `stapler` 把 ticket 附到分发包上**，这样用户离线时 Gatekeeper 也能验证；**而 zip 虽然能公证却不能 staple**（独立二进制同理）[3]。**所以最终分发物必须是 `.dmg`（或 `.pkg`），不能只发 zip**——这一步搞错会导致离线用户打开失败，且极难排查。

**dmg 打包工具的选择很明确：Tauri 内置 bundler 先够用，要更好看再上 `create-dmg/create-dmg`（MIT，2026-07-02 有推送）。** Tauri 的 `bundle.targets = ["dmg"]` 配合 `bundle.dmg.background`、`bundle.dmg.windowSize`、`icon` 就能出一个带背景图与拖拽指示的 dmg，无需额外工具。`create-dmg` 是一个 Shell 脚本，适合在 CI 里做后处理（自定义布局、多语言 README 软链）。**`appdmg`（Node）与 `electron-builder` 不引入**——前者是 Node 生态且与 Tauri 产物耦合麻烦，后者整个前提是 Electron。**`mitchellh/gon` 必须显式排除：该仓库已于 2023-10-31 归档**[10]，它的价值只剩「历史上大家怎么调 notarytool」的阅读价值，新 CI 一律直接写 `xcrun notarytool`。`indygreg/apple-codesign`（`rcodesign`）是纯 Rust 的签名/公证实现，理论上能在 Linux 上交叉签名，**但 Apple 的 notarization 服务需要 Apple ID 凭据与网络，实际收益有限**，仅在「必须在非 Mac CI 上出包」时才评估，本次标注为 **需核实现状**（仓库本次未取到元数据）。

**`tauri-plugin-updater` 在自用场景下可以不接，但要预留。** 它只支持桌面端（`autostart`、`updater`、`window-state`、`positioner`、`single-instance` 在 iOS/Android 均为 ❌）[4]。建议：v1.0 不发 updater，改为「关于页显示当前版本 + 一个「检查更新」按钮打开 GitHub Releases 页」；等真有分发需求再接 updater 并配 Tauri 的签名密钥。**不要半接**——updater 需要一对签名密钥与一个返回 JSON 的端点，配错了会把自动更新变成自动故障。

**落地建议（四条）**

1. CI 里 x64  job 用 `runs-on: macos-15-intel`，**同时**保留一个 `macos-latest`（Arm64）job 做「至少能编译」的守卫，但发布件只取 x64。
2. 签名身份通过 `APPLE_SIGNING_IDENTITY` 环境变量 + `KEYCHAIN_PROFILE` 传入，**证书用 `actions/upload-artifact` 绝不进仓库**；`notarytool` 用 `--keychain-profile` 而非 `--password`。
3. dmg 卷名与 App 名保持一致（`Workbench`），否则拖拽区域的 AppleScript 定位会错位；背景图用 2x  retina 尺寸。
4. 每次发版在本地用 **一台真实的 Intel Mac**（或至少清掉 quarantine 后）验证：拖入 /Applications → 首次启动 → 菜单栏出现 → 手机扫码连通 → 传一个 100MB 文件 → 触发一次备份。这六步是最低验收集。

## 十一、工程支撑：八个小决定，决定了这个 App 三年后还能不能改

**SQLite 层：`rusqlite` + WAL + `refinery` 迁移，别上 ORM。** `rusqlite/rusqlite`（MIT，最后推送 2026-11-26）是同步 API，在 axum handler 里配 `r2d2` 池或单连接 `Mutex` 都很直观；`sqlx`（本次因仓库重定向未取到元数据，**需核实**）的编译期宏检查很香，但它要 async runtime 贯穿、且 `SQLX_OFFLINE` 在 CI 里偶有坑，对六张表的规模是过度投资。**WAL 是必须的**：`PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000;`——WAL 让「axum 读 + Tauri 写 + 备份 VACUUM」三者不互相阻塞，这是单进程多任务的关键。**备份时 `VACUUM INTO` 走独立连接，别在持有写锁时调用。**

迁移用 `rust-db/refinery`（MIT，最后推送 2026-11-01）或 `sqlx migrate`，**迁移文件必须是纯 SQL 且纳入 manifest 备份**（恢复时要能重放）。规则只有一条：**只加列不改列、只加表不删表**，破坏性变更走「加新列 → 双写 → 下线旧列」三步，因为多端 + 备份恢复的场景下没有「所有人同时升级」这个前提。

**配置：serde + TOML，路径固定 `~/Library/Application Support/Workbench/config.toml`。** 字段包括 `listen_port`、`lan_ip_override`、`files_dir`、`backups_dir`、`weather:{lat,lon,city}`、`webdav:{endpoint,username, app_password_keychain_ref}`、`backup:{keep_local_n, encrypt}`。**应用密码不进 config.toml**，进 Keychain（`security add-generic-password`），配置文件里只存 service 名——这一条不要省，因为 config.toml 会被 `tar` 进备份。

**日志：`tracing` + `tracing-subscriber`（均 MIT，`tokio-rs/tracing` 最后推送 2026-11-12）。** 输出两套：stderr 走人类可读格式（开发），文件走 JSON 行（`~/Library/Logs/Workbench/app.log`，滚动 5×10MB）。**必须记录的五类事件**：配对成功/失败、上传 init/complete/校验失败、WS 连接与断开（带 client_id）、备份每阶段耗时与结果、WebDAV 每次请求的状态码与耗时。这些是用户报「文件传了但没收到」时唯一的破案线索。

**错误：`anyhow`（Apache-2.0）用在 main 与命令层，`thiserror`（Apache-2.0）用在库层定义 `enum WorkbenchError`。** 分界标准是「这个函数会被 match 吗」——会，就用 thiserror 定义具体变体；不会（只是往上抛），就用 anyhow。**禁止 `unwrap()` 出现在任何 handler 里**，用 `anyhow::Context` 补人类可读上下文。

**通知：`tauri-plugin-notification`**（在 plugins-workspace 内，全平台 ✅）用于「收到文件」「备份完成/失败」；**不要**为了省一个插件去调 `mac-notification-sys`，因为前者在 P1 切 Tauri Mobile 时不用改代码。

**开机自启：`tauri-plugin-autostart`**（Mac ✅ / 移动端 ❌[4]）。它底层在 macOS 上用的就是 `~/Library/LaunchAgents` 的 plist，**不需要手写 launchd 配置**；若将来要更精细（例如「仅在充电时启动」），再退回落 `launchd` plist 自己管理。菜单栏 App 自启后应该是 `LSUIElement` 态，不抢焦点——这点要实测。

**测试分三层，且第三层是本项目最划算的投资。** ① Rust 集成测试：起 axum 在随机端口，用 `reqwest` 打全链路（配对→发消息→传文件→校验哈希→查待办），`tempfile` 造 SQLite；② Playwright 测 Web 页：两个浏览器上下文模拟双端，验证 WS 广播与断点续传 UI；③ **SQLite 文件可直接读的验收**——这是本地优先架构独有的红利：测试跑完直接打开 `.sqlite` 断言行数与字段，**不需要 mock、不需要清库**，比任何服务型项目都好测。

**文件变化监听：`notify` crate 本次未取到 License 字段（`lic: None`），标注需核实**[13]。在确认前，收件目录刷新用更土但零风险的方案：上传完成时由服务端主动广播（本来就有这个事件）+ 面板每 5s 轮询一次目录 mtime。**只有当用户可能绕过 App 直接往 `~/Workbench/Files` 丢文件时才需要 inotify/FSEvents**，那是 nice-to-have，不值得为一个 License 不明的依赖冒险。

**落地建议（四条）**

1. 一键开发脚本 `just dev`（或 `make dev`）同时起 `tauri dev` 与一个 `cargo run --bin seed` 造测试数据，避免每次手动造消息与文件。
2. 所有路径通过 `dirs::data_dir()` / `home_dir()` 解析，禁止硬编码 `/Users/xxx`；`~/Workbench/*` 首次启动自动创建并 `chmod 700`（里面有聊天记录）。
3. 版本号单一真源：`tauri.conf.json` 的 `version` 由 `Cargo.toml` 注入， manifest 与设置页都读它，避免三处不一致。
4. 依赖审计进 CI：`cargo deny check licenses` 配一张允许清单（MIT / Apache-2.0 / BSD-2-Clause / BSD-3-Clause / MPL-2.0 / CC0 / Unicode-DFS-2016），**任何 GPL/AGPL/无 License 的新依赖直接让 CI 红**。这一条把本章所有 License 分析变成了可持续执行的机制，而不是一次性的文档。

## 十二、后期原生 App 规划：协议今天冻结，欠的是后台与系统能力

**技术选型结论：P1 用 Tauri Mobile 复前端，P2 在真正需要原生能力的地方写 Kotlin/Swift，不要全盘 Flutter 重写。** 理由来自 Tauri 官方插件矩阵本身：`sql`、`upload`、`http`、`websocket`、`notification`、`log`、`store`、`clipboard-manager`、`deep-link`、`barcode-scanner`、`biometric`、`nfc` 在 iOS/Android 上都有支持标记[4]。这意味着「SQLite + 分块上传 + WS + 通知」这四件核心事在 Tauri Mobile 里不用重写。**而 `autostart`、`updater`、`window-state`、`positioner`、`single-instance` 在移动端明确 ❌**[4]——这恰好圈出了必须写原生代码的范围：后台保活、自启动、窗口管理。这个边界比「选 Flutter 还是原生」的口水战有用得多。

**Flutter 的唯一优势是 LocalSend 已经用它证明了跨平台可行性**，但代价是要把六项功能的前端用 Dart 重写一遍，且 LocalSend 是 Apache-2.0（可复用），它的 `packages/` 里确实有可借的局域网发现与传输代码。**决策建议**：如果 P2 阶段发现 Tauri Mobile 在 iOS 后台网络上的能力确实不够（WebView 在后台会被冻结，WS 必断），再考虑用 Flutter 或纯原生重写**网络层**，前端保留。这是「先 proving 再投入」的顺序，不要提前押注。

**数据契约必须从 P0 就按「原生客户端也能用」来设计，这是本章唯一要求今天做的事。** 具体五条：① 所有端点返回纯 JSON，不用任何 Tauri 专有 `invoke` 通道承载业务数据（`invoke` 只用于「选目录」「读 Keychain」这类系统能力）；② 认证用 `Authorization: Bearer <token>` header，不用 cookie——原生 App 管 header 比管 cookie jar 简单；③ 上传协议用 tus 语义（`Upload-Offset` 由服务端权威），原生端 `URLSession` / OkHttp 都能直接实现；④ WS 帧带 `v: 1` 字段，服务端对未知版本返回明确错误而非静默忽略；⑤ **不返回任何 HTML**（除 `/pair` 提示页），原生端不需要解析 HTML。做到这五条，P0 的手机浏览器页与 P2 的原生 App 是同一个客户端的两个实现，服务端零改动。

![四阶段能力覆盖度](figures/fig_native_phases.png)

*图 4：四个阶段的客户端能力覆盖度（主观评估，满值 4）。协议层从 P0 起不变，落差集中在后台存活与系统能力。数据来源：本报告评估；权限约束依据 Apple 开发者文档[5]与 Android 17 本地网络保护变更报道[6]。*

**iOS 侧的权限清单（这一节照着抄进 Info.plist 即可）。** `NSLocalNetworkUsageDescription` 是硬要求：Apple 官方文档明确该键自 **iOS 14.0 / iPadOS 14.0 / macOS 11.0 / visionOS 1.0** 起适用，文案是「告诉用户 App 为何请求本地网络访问」，**任何直接或间接使用本地网络的 App 都必须包含，包括使用 Bonjour 及基于 Bonjour 实现的服务，以及到本地主机的直接单播或组播连接**[5]。配套 `NSBonjourServices` 白名单（数组，形如 `_workbench._tcp`），**不写白名单的后果是系统弹窗里显示的服务名不完整、用户更容易拒绝**。首次发起本地网络连接时系统会弹「允许 App 访问本地网络」——**这个弹窗一旦被拒，用户必须去系统设置里手动打开**，所以 App 必须在连接失败时给出明确的引导文案与跳转按钮，否则用户会以为 App 坏了。**后台是 iOS 上最大的坎**：切后台后 WebView/App 的网络会被挂起，WS 必断；可行的是 `beginBackgroundTask` 争取约 30 秒、或声明 `voip`/`audio` 后台模式（审核风险高，本场景不适用）。**诚实的结论是：iOS 端「后台常驻收消息」做不到，只能「回前台立即重连 + after_seq 补漏」**——这恰好是第四章已经设计好的机制，所以产品语义不需要改，只需要在设置页说明。

**Android 侧的权限清单与一个必须自行核实的点。** 已知事实：Android 17 引入「本地网络保护」，App 不能再未经用户同意扫描家庭 Wi-Fi 摸清电视与摄像头[6]，这与 iOS 14 的本地网络隐私是同向演进。**但本次核对未能取得 developer.android.com 的官方 behavior-changes 原文**（该域名被网络策略拦截），因此以下三项**标注为需核实，施工前必须自行打开官方文档确认**：① 权限常量的准确名称（用户给定为 `ACCESS_LOCAL_NETWORK`）；② 引入该权限的 targetSdk 级别（用户给定为 Android 17 / targetSdk 37）；③ 未获授权时的失败症状（用户描述为 TCP 连接超时 / UDP 返回 EPERM）。**为什么这三条值得较真**：如果症状真是「TCP 静默超时」而非「连接被拒立即报错」，那么 App 层的超时设置必须显著缩短（否则用户会看到长达数十秒的转圈），且必须区分「没权限」与「Mac 关机」两种失败——前者要引导授权，后者要提示检查 Mac。这两者的用户引导完全不同，混为一谈会让整个 App 显得不可靠。**后台保活**：Android 侧可用前台服务（`ForegroundService` + 持续通知）实现真正的长连，代价是常驻一条通知；建议做成用户可开关，默认关。

**四个开源参照项目各自只看一样东西，且三个必须排除。**

| 项目 | License | 看什么 | 能否复用代码 |
|---|---|---|---|
| `localsend/localsend` | Apache-2.0 | Flutter+Rust 的 FFI 组织、`rust-toolchain.toml`、多平台构建脚本、`CODE_SIGNING.md` | ⚠️ 可借构建与签名脚本，业务逻辑不搬 |
| `KDE/kdeconnect-android` | **GPL-2.0** | LAN 设备「首次信任」交互与后台保活策略 | ❌ 否（GPL，且是 Kotlin） |
| `bitfireAT/davx5-ose` | **GPL-3.0** | WebDAV 认证流程、后台同步调度、账户管理 | ❌ 否（GPL-3.0），且它做 CalDAV/CardDAV **不是文件同步** |
| RustDesk | **非标准/商业条款（需核实）** | 仅其局域网直连打洞思路 | ❌ 否：明确不做远控与公网穿透，且许可条款不允许随意再分发 |

KDE Connect 的 iOS 端**没有官方客户端**，这在选型时是个信息而非缺陷——它说明「LAN 协同 App 在 iOS 上的后台限制」是行业共性难题，不是本产品的实现水平问题。Nextcloud 官方 Android 客户端在 2024 年末被 Google 撤销「所有文件访问」权限、2025 年 5 月才恢复[14]，这条新闻的真正价值是提醒：**P2 做「把收到文件存到用户指定目录」时，走 Storage Access Framework (SAF) 而不是申请全盘访问**，否则可能在上架时被卡。

**分阶段路线（每阶段的退出条件要可验收）。**

- **P0（本期，Mac + 手机浏览器）**：交付物就是本文档描述的 dmg。退出条件：手机浏览器扫码连通、传 100MB 文件校验通过、聊天多端广播、备份到坚果云并 GET 回执成功。**此阶段冻结 JSON 契约。**
- **P1（Tauri Mobile 复用前端）**：`tauri mobile init` 加 iOS/Android 壳，前端代码复用率目标 >90%，只重写「选目录 / Keychain / 通知权限」三个平台桥。退出条件：iOS 与 Android 真机都能完成 P0 的全部六项验收项。**不新增服务端功能。**
- **P2（原生能力补齐）**：Kotlin 写前台服务 + OkHttp 分块上传 + SAF 文件提供器；Swift 写 `NSURLSession` 后台传输 + 本地网络权限引导 + 文件提供器（`UIDocumentPicker` 导出）。此阶段才引入 push（APNs / FCM）——**但要注意推送需要服务端，而本产品没有公网服务端**，所以现实方案是「本地通知 + 回前台同步」，真正的远程推送需要额外引入一个极简中继，那已经越出当前硬约束，须单独决策。
- **P3（双端发布）**：iOS 上架（`NSLocalNetworkUsageDescription` 审核会被问到用途，准备好说明文案与演示视频）、Android 上架（国内厂商 ROM 需各自适配后台白名单，实测华为/小米/OPPO/vivo 的省电策略会杀前台服务）。

**落地建议（四条）**

1. 现在就在仓库里建 `docs/api-contract.md`，把本章五条契约写死并配一份 `openapi-ish` 的 JSON 示例；P1 的验收标准是「不改服务端一行代码」。
2. P0 阶段就把 WS 帧与上传协议写成一个独立的 `protocol` crate，Mac 端与未来的原生端共用类型定义（Kotlin/Swift 用生成的模型或手写镜像）。
3. Android 权限的三项待核实内容，在 P1 动手前用一台 Android 17 真机跑一个 20 行的探针 App 确认症状，把结论写进 `docs/android-lan-permission.md`。
4. 不要为「将来做原生」提前引入 Flutter / KMP / RN 中的任何一个。P0 的工期应该 100% 花在把六项功能做对上，架构上的准备只需要「契约干净」这一件事。

## License 风险分级：三档判定与一条硬冲突

**A 档｜可直接进入闭源 dmg（MIT / Apache-2.0 / BSD / MPL-2.0 / 公有领域）。** 本档覆盖：`tauri-apps/tauri`（Apache-2.0/MIT）、`tokio-rs/axum`（MIT）、`seanmonstar/warp`（MIT）、`actix/actix-web`（Apache-2.0）、`snapview/tokio-tungstenite`（MIT）、`rusqlite/rusqlite`（MIT）、`rust-db/refinery`（MIT）、`tokio-rs/tracing`（MIT）、`dtolnay/anyhow` 与 `thiserror`（Apache-2.0）、`seanmonstar/reqwest`（Apache-2.0）、`keepsimple1/mdns-sd`（Apache-2.0）、`tauri-apps/plugins-workspace`（Apache-2.0）、`tus/tusd` 与 `tus-js-client`（MIT）、`schollz/croc`（MIT）、`magic-wormhole/magic-wormhole`（MIT）、`rclone/rclone`（MIT）、`restic/restic`（BSD-2-Clause）、`kopia/kopia`（Apache-2.0）、`str4d/rage`（Apache-2.0）、`FiloSottile/age`（BSD-3-Clause）、`create-dmg/create-dmg`（MIT）、`GothenburgBitFactory/taskwarrior`（MIT）、**`6tail/*` 全家桶与 `tyme4ts`（全部 MIT）**、`yuangu/sxtwl_cpp`（BSD-3-Clause）、Snapdrop 需例外（见下）。

义务只有两条：**保留 LICENSE 与版权声明**（在「关于」页放一份聚合的 `THIRD_PARTY_LICENSES.md`，Tauri 的 `bundle.licenseFile` 可自动打包）、**Apache-2.0 项目若修改了文件需在 NOTICE 中说明**。这两条用 `cargo about` 或 `cargo deny` 自动生成即可，不构成实际负担。

**B 档｜只能借鉴思路或仅在构建期使用（GPL / AGPL / LGPL / MPL 的传染面）。** 包括：`copyliu/cnlunar` 与 `pyLunarCalendar`（**GPL-3.0**）、`SnapDrop/snapdrop`（**GPL-3.0**，19,712★，最后推送 2025-02-10——它的浏览器 P2P 代码一行业务都不能进闭源包，只能学 UI）、`go-vikunja/vikunja` 与 `AppFlowy-IO/AppFlowy`（**AGPL-3.0**，含网络条款）、`KDE/kdeconnect-android`（**GPL-2.0**）、`bitfireAT/davx5-ose`（**GPL-3.0**）、`syncthing/syncthing`（**MPL-2.0**，文件级 copyleft，若真要引需把修改文件开源，本项目结论是不引）、`open-meteo/open-meteo` 服务端（**AGPLv3**，但本产品只调 HTTP API 不部署不修改，不触发；数据侧是 CC BY 4.0 需署名）[12]。

**C 档｜必须排除（无 License / 已归档 / 商业或源码可见条款 / 明确越界）。** 包括：`mitchellh/gon`（**已归档 2023-10-31**，MIT 但停止维护，不进新 CI）[10]、`skydancep/sxtwl` 与 `warmb2009/sxtwl_swig_py` 等**无 License 字段**的仓库（无许可 = 保留所有权利，法律上等于不能碰）、`notify-rs/notify`（本次 API 返回 `license: None`，**需核实**后再决定是否引入）[13]、RustDesk（**非标准许可，含商业/源码可见条款，需核实**；且远控与穿透明确在本项目「不做」清单内）、`grandcat/zeroconf`（License `NOASSERTION` 且 2023-12 后无推送）、`borgbackup/borg`（License `NOASSERTION`，**需核实**；且本项目不引备份工具运行时）、`duplicati/duplicati`（License `NOASSERTION`）、`localsend/protocol`（仓库**无 License 字段**，因此只能读文档理解协议、不得复制其文本或代码）。

**`cnlunar` 的 GPL-3.0 与闭源 dmg 的冲突是本次唯一的硬冲突，值得把话说满。** GPL-3.0 的 copyleft 要求：分发基于 GPL 作品的衍生作品时，必须整体以 GPL-3.0 提供完整对应源代码。`.dmg` 是典型的「分发」行为（Convey），把 `cnlunar` 的宜忌算法或它的数据表编进 App，无论静态链接、源码复制还是「翻译重写」（实质性复制），都会触发该义务，而这与「闭源分发」直接矛盾。**规避路径只有一条且是干净的**：用 MIT 的 6tail 库在**构建期**生成事实性 JSON，运行时二进制不含 GPL 代码。补充说明：历法计算结果（干支、节气、朔望时刻）属于天文事实，不受版权保护；但**宜忌条文的具体编排与神煞取值表**可能构成有独创性的数据库表达，稳妥做法是保留 6tail 的 MIT 声明在 `THIRD_PARTY_LICENSES.md` 中，并注明「宜忌数据由 6tail Lunar（MIT）生成」。**这不是法律意见**，正式分发前建议请律师过一遍，尤其是准备收费时。

**机制比文档可靠：把 License 判定写进 CI。** 配 `cargo deny` 的 `licenses` 段，允许清单只列 A 档的 SPDX ID，`deny = "copyleft"` 并把 GPL/AGPL/GFDL/unlicense 显式列为拒绝；新增依赖一旦落入 B/C 档，PR 直接红。这比任何清单都耐用，因为它管得住三个月后的自己。

## workbudyai 可直接执行的 clone 清单

**总原则：`refs/` 不进 `Cargo.toml`、不进 Xcode 工程、不进 CI，它是只读资料区。** 建议在仓库根建 `refs/` 与 `refs/README.md`（写明每个目录的来源 commit、抓取日期、只看什么），并把 `refs/` 加进 `.gitignore` 或单独 git submodule 只读管理，避免误把别人的 LICENSE 一起提交进主仓库造成「看起来像混入」的审计困惑。

```bash
# 在【仓库根目录】执行（不要 cd refs，旧版此处会嵌套成 refs/refs/…）；
# 可直接执行的完整修正版见本包 refs_clone.sh
mkdir -p refs

# ---------- 1. 桌面壳与菜单栏 ----------
git clone --depth 1 https://github.com/tauri-apps/tauri.git refs/tauri
#   只需读：crates/tauri/src/tray/（tray-icon 封装）、crates/tauri-runtime-wry/（macOS 事件循环）
#           examples/ 里带系统托盘的示例、tauri.conf.json 的 trayIcon 段落
#   不要读：整个前端绑定层（体积大且与本需求无关）
git clone --depth 1 https://github.com/tauri-apps/plugins-workspace.git refs/tauri-plugins
#   只需读：plugins/notification、plugins/autostart、plugins/sql、plugins/upload 的 README
#           与 permissions/ 目录（capability 权限标识符的权威清单）
#   关键文件：根目录 README 的平台支持矩阵表（决定哪些插件移动端可用）

# ---------- 2&3. 协议、发现与全链路参照（最重要的一个） ----------
git clone --depth 1 https://github.com/localsend/localsend.git refs/localsend
#   只需读：server/（Rust 服务端，看它怎么起 HTTP、怎么处理分块）、
#           cli/（无 UI 客户端，最接近本产品的「纯服务端」形态）、
#           rust-toolchain.toml、Cargo.toml（依赖选型）、
#           CODE_SIGNING.md（macOS 签名与公证的实操笔记）、
#           support/（打包与发布脚本）
#   不要读：app/（Flutter UI，量大且与本产品交互不同）、packages/（暂不）
git clone --depth 1 https://github.com/localsend/protocol.git refs/localsend-protocol
#   只需读：README.md（Protocol v2.2 全文，重点 §1 Defaults / §3 Discovery / §4-5 双向传输）
#   注意：该仓库无 LICENSE 文件 → 只读不抄，实现自己写
git clone --depth 1 https://github.com/keepsimple1/mdns-sd.git refs/mdns-sd
#   只需读：examples/（register/unregister 最小示例）、src/service_info.rs
git clone --depth 1 https://github.com/kennytm/qrcode-rust.git refs/qrcode-rust   # 归属需核实
#   只需读：README 的 PNG 渲染示例；或直接放弃 Rust 侧生成，改前端 npm 包

# ---------- 5. 文件快传与断点续传 ----------
git clone --depth 1 https://github.com/tus/tusd.git refs/tusd
#   只需读：pkg/handler/ 里 Upload-Offset / PATCH 处理逻辑、README 的协议章节
#   判断：借语义，不部署 Go 服务
git clone --depth 1 https://github.com/schollz/croc.git refs/croc
#   只需读：README 与 src/ 里本地发现 + 密码学配对那一层（体验参考）
git clone --depth 1 https://github.com/syncthing/syncthing.git refs/syncthing
#   只需读：lib/ 的块哈希与版本/冲突命名策略；读完就删，绝不引入（MPL + 违反「不做自动同步」）

# ---------- 6. 天气 ----------
#   不 clone：只调 HTTP。Open-Meteo 仓库是 AGPLv3 服务端，clone 了也别把代码放进工程
#   必做：浏览器打开 https://open-meteo.com/ 与仓库 README 的 "Data License" 段，抄下署名要求
curl -s "https://api.open-meteo.com/v1/forecast?latitude=29.65&longitude=91.14&current=temperature_2m,weather_code&timezone=auto" | head -c 600
#   ↑ 拉萨坐标实测一次，确认字段与中文时区行为（这一步比 clone 有用）

# ---------- 7. 黄历（高风险，严格隔离） ----------
git clone --depth 1 https://github.com/6tail/lunar-python.git refs/lunar-python     # MIT ✅
#   必读：README（支持范围与字段）、src/lunar_python/ 里 LunarDay 的 getDayYi/getDayJi、
#         EightChar/LunarUtil Constants 中的宜忌与神煞表（确认字段够用）
#   用法：写一个 tools/gen_almanac.py 跑 1901-2100，产出 JSON 后本仓库不再依赖 Python
git clone --depth 1 https://github.com/6tail/tyme4ts.git refs/tyme4ts               # MIT ✅
#   只读 README 与类型定义，判断它是否比 lunar-python 更适合做生成器（半小时决策）
git clone --depth 1 https://github.com/copyliu/cnlunar.git refs/cnlunar-gpl-DO-NOT-USE  # GPL-3.0 ⛔
#   只用于抽 100 天做交叉验证；目录名带 DO-NOT-USE，且加进 .gitignore，禁止任何 import
#   sxtwl：不 clone。yuangu/sxtwl_cpp 是 BSD-3-Clause 可用但无必要；其余封装无 License

# ---------- 8. 待办 ----------
git clone --depth 1 https://github.com/GothenburgBitFactory/taskwarrior.git refs/taskwarrior  # MIT
#   只需读：src/Task.cpp 与 taskchampion/ 的字段与状态语义（借模型不借代码）
#   不 clone：vikunja / AppFlowy（AGPL-3.0，碰都不能碰）、Focalboard / Super Productivity
#             （本次未取到 License，需核实；且价值只在交互，看截图即可）

# ---------- 9. 备份与 WebDAV ----------
git clone --depth 1 https://github.com/rclone/rclone.git refs/rclone                # MIT
#   只需读：backend/webdav/（各家服务的 vendor 兼容开关清单——这是最有价值的部分）
git clone --depth 1 https://github.com/restic/restic.git refs/restic                # BSD-2-Clause
#   只需读：doc/design.rst 与内部 repository/ 的 manifest/snapshot 结构；不引入运行时
git clone --depth 1 https://github.com/str4d/rage.git refs/rage                     # Apache-2.0
#   只需读：rage/src/ 的口令加密 API 用法（若开启可选加密）
#   不 clone：gon（已归档 2023-10-31）、Duplicati / Borg（License NOASSERTION，需核实）

# ---------- 10. 打包分发 ----------
git clone --depth 1 https://github.com/create-dmg/create-dmg.git refs/create-dmg    # MIT
#   只需读：create-dmg 脚本本身（AppleScript 拖拽布局那一段），CI 里直接调用
#   不 clone：appdmg / electron-builder（Node+Electron 前提，与 Tauri 不匹配）

# ---------- 11. 工程支撑 ----------
#   全部走 crates.io 依赖，不需要 clone：rusqlite / refinery / tracing / anyhow /
#   thiserror / reqwest / tauri-plugin-* / sha2 / blake3 / async-stream / serde / toml
#   notify crate License 需核实（API 返回 None），核实前不引入

# ---------- 12. 后期原生 ----------
git clone --depth 1 https://github.com/KDE/kdeconnect-android.git refs/kdeconnect-android  # GPL-2.0 ⛔ 只读
#   只需读：后台服务与「首次设备信任」交互；一行代码都不能复制
git clone --depth 1 https://github.com/bitfireAT/davx5-ose.git refs/davx5-ose              # GPL-3.0 ⛔ 只读
#   只需读：app/ 里 WebDAV 认证与账户管理；注意它做 CalDAV/CardDAV，不做文件

# ---------- 收尾：把只读区标干净 ----------
for d in cnlunar-gpl-DO-NOT-USE syncthing kdeconnect-android davx5-ose localsend-protocol; do
  [ -d "refs/$d" ] && rm -rf "refs/$d/.git" && touch "refs/$d/READ_ONLY_DO_NOT_LINK.txt"
done
printf '\nrefs/\nrefs/**\n' >> .gitignore
echo "done"; du -sh refs/* | sort -h | tail -20
```

**三类使用方式的区分要写进 `refs/README.md`**：① **只读 README/文档**（`tauri`、`tyme4ts`、`taskwarrior`、`create-dmg`、`restic`、`davx5-ose`、`kdeconnect-android`、`syncthing`）—— clone 只是为了离线可查，不必读源码；② **精读具体文件**（`localsend/{server,cli,CODE_SIGNING.md}`、`localsend-protocol/README.md`、`rclone/backend/webdav/`、`lunar-python` 的 `LunarDay` 与常量表、`mdns-sd/examples/`）—— 这些是承重实现参考；③ **唯一需要「运行」的**（`lunar-python` 的 `tools/gen_almanac.py`）—— 它跑在构建期、产物是 JSON、运行期无痕。凡不在②③之列的 clone，读完就 `rm -rf`。

## 不要引入的东西：给 workbudyai 的显式排除清单

**下列项目在本次研究中被明确排除，理由是硬约束或 License，不是「暂时不用」。若后续有人提议加回，请先推翻对应理由。**

| 排除项 | 排除理由 | 对应硬约束 |
|---|---|---|
| **Syncthing** | 双向持续自动同步，与「手动触发 + 收件目录」语义根本冲突；且是 MPL 文件级 copyleft，引入即增审计负担 | 明确不做自动同步 |
| **restic / Kopia / Borg / Duplicati 作为运行时** | 仓库模型需数十至数百请求/次备份，撞坚果云 600 次/30min 配额；且假设服务端支持仓库一致性语义，坚果云未承诺 | WebDAV 目标固定坚果云；手动备份 |
| **自建 dufs / Nextcloud 作为 WebDAV 目标** | 硬约束写明 WebDAV 目标固定坚果云；换目标等于换产品 | WebDAV 目标固定为坚果云 |
| **Tailscale / 任何 VPN 或公网穿透** | 硬约束「零公网入站、零端口映射」 | 不做公网访问 |
| **投屏 / 远控（RustDesk 等）** | 明确不做投屏；RustDesk 许可含商业条款且需公网中继 | 不做投屏、零公网 |
| **Homepage / Heimdall 类聚合盘** | 明确不做；且它们是「聚合别人的服务」，本产品自己是服务 | 不做 Homepage 聚合盘 |
| **Joplin / 任何知识库** | 明确不做；待办的「note」字段不等于知识库，不要顺势长成笔记 App | 不做 Joplin 知识库 |
| **账号体系 / OAuth / 用户表** | 硬约束不做账号；设备身份用 fingerprint + 配对 token 已足够 | 不做账号体系 |
| **vikunja / AppFlowy / Matrix-Synapse / Rocket.Chat / Zulip 服务端** | 全部 AGPL 或带完整服务端与账号体系；代码进闭源包触发 copyleft，部署则违反「单进程单交付物」 | 单进程；不做账号；闭源分发 |
| **cnlunar / pyLunarCalendar** | GPL-3.0，与闭源 `.dmg` 直接冲突 | 黄历需闭源可用 |
| **无 License 的 sxtwl 封装 / notify（未核实）** | 无许可 = 保留所有权利，法律上不可用 | 合规底线 |
| **gon** | 已于 2023-10-31 归档，停止维护；`xcrun notarytool` 是 Apple 官方路径 | 打包分发可持续性 |
| **Electron / appdmg / electron-builder** | 与「Tauri 2 + Rust」收敛结论冲突；会把单进程模型拆成 Node 子进程 | 推荐 Tauri 2；单进程 |
| **tus-js-client / tusd 作为依赖** | 协议值得照抄，但 Go 服务端与重客户端抽象在 12 个端点的规模下是净负担 | 单进程内嵌 axum |
| **自签 TLS 做「局域网加密」** | 浏览器会拦自签证书，用户点「继续」后安全性为零，纯增复杂度与配对摩擦 | 局域网明文是已知且接受的取舍 |
| **CRDT / Automerge / Yjs 做待办合并** | 待办字段少、冲突低频，乐观锁 + 人工裁决代码量十分之一且行为可预测 | 待办为本地 SQLite CRUD |
| **iOS 远程推送（APNs）/ FCM** | 需要公网服务端中继，违反零公网入站；P2 阶段若真要做须单独立项决策 | 零公网入站 |
| **任何「顺手加个 Redis / Docker / 数据库服务」** | 单一交付物、数据主在 Mac 本地 SQLite + 普通目录；引入外部服务即破坏「所有格式可搬走」 | 单一交付物；数据可搬走 |

**一条元规则**：每当有人（包括 AI 助手）说「业界通常还会加 X」，先问三句——它是否引入了第二个进程？它是否需要公网？它是否让 `~/Workbench/` 之外产生了不可搬走的状态？三问有一答「是」，就不加。

## 最小可用借鉴组合：如果只看 5 个仓库

**① `localsend/localsend`（+ 它的 `protocol` 仓库 README）—— 唯一必读。** 一个仓库同时给出「LAN 设备发现 + 双向文件传输 + 文本消息 + Rust 服务端结构 + macOS 签名公证笔记」五份参考。读 `server/`、`cli/`、`CODE_SIGNING.md` 与 Protocol v2.2 文档，四小时能建立起整个产品的技术直觉。**这是投入产出比最高的一份，其余四份都是补漏。**

**② `6tail/lunar-python`（MIT）—— 唯一有 License 硬约束的模块，早定早安心。** 半小时内确认它的宜忌/神煞字段够用，写 30 行脚本预生成 1901–2100 JSON，黄历模块就此永久离线、永久无 GPL 风险。**这件事拖到后期做，返工代价是整个模块重写。**

**③ `rclone/rclone` 的 `backend/webdav/` —— 坚果云兼容性的答案库。** 不引入 rclone，但它为各家非标准 WebDAV 服务积累的 vendor 兼容开关，正好覆盖本章列出的八个「需核实」项。读完再写自己的 50 行探针脚本，能少踩两三轮。

**④ `tauri-apps/plugins-workspace` 的 README 平台矩阵 —— 一张表决定后期原生路线的可行性。** 它明确告诉哪些能力跨端可用（`sql`/`upload`/`http`/`websocket`/`notification`）、哪些只能 Mac（`autostart`/`updater`/`window-state`）。**这张表的价值在于把「后期要不要换 Flutter」这个争论，变成一个有答案的工程问题。**

**⑤ `create-dmg/create-dmg` —— 交付物的最后一公里。** Intel dmg 是用户唯一看得见的东西，拖拽布局与背景图的质量直接决定「这像不像一个正经 App」。脚本只有几百行 Shell，读一遍就能改。

**若只能多看一个**：看 `restic` 的 `doc/design.rst`。不是要用它，而是它的 manifest / snapshot / 内容寻址设计会让人明白「为什么不选 restic」——理解一个方案为什么不适合，比照着抄一个方案更能防住后续的架构反复。

## 引用来源

[1] https://raw.githubusercontent.com/actions/runner-images/main/README.md
> "macOS 26 | x64 | `macos-latest-large`, `macos-26-intel`, `macos-26-large`"；"All macOS 14 images retired from GitHub Actions on November 2, 2026. macOS 14 Intel images remain available only in Azure DevOps until November 23, 2026."

[2] https://www.cnenergynews.cn/article/4REjCA1fVCE
> "苹果此前宣布，macOS 26 Tahoe 是最后一个支持英特尔架构 Mac 的正式版系统，下一代 macOS 27 将仅支持苹果自研芯片。"

[3] https://developer.apple.com/documentation/security/notarizing_macos_software_before_distribution/customizing_the_notarization_workflow
> "Use `xcrun` to invoke the `notarytool` command with the `submit` option"；"you should also attach the ticket to your software using the `stapler` tool"；"While you can notarize a ZIP archive, you can't staple to it directly."

[4] https://raw.githubusercontent.com/tauri-apps/plugins-workspace/v2/README.md
> "| autostart | ✅ | ✅ | ✅ | ❌ | ❌ |"；"| sql | ✅ | ✅ | ✅ | ✅ | ✅ |"；"| updater | ✅ | ✅ | ✅ | ❌ | ❌ |"（列序：Win / Mac / Lin / iOS / And）

[5] https://developer.apple.com/documentation/bundleresources/information_property_list/nslocalnetworkusagedescription
> "iOS 14.0+iPadOS 14.0+macOS 11.0+visionOS 1.0+"；"Any app that uses the local network, directly or indirectly, should include this description. This includes apps that use Bonjour and services implemented with Bonjour, as well as direct unicast or multicast connections to local hosts."

[6] https://www.163.com/dy/article/LCKC2USE05568E38_pdya11y.html
> "有了新推出的'本地网络保护'功能，应用不能再未经你同意就偷偷扫描你家 Wi-Fi，把智能电视、安全摄像头这些联网设备摸得一清二清。"

[7] https://www.sqlite.org/backup.html
> "The Online Backup API … allows the contents of one database to be copied into another database file … The copy operation may be done incrementally, in which case the source database does not need to be locked for the duration of the copy."；"The VACUUM INTO command will make a vacuumed copy of a live SQLite database into a separate file."

[8] https://raw.githubusercontent.com/localsend/protocol/main/README.md
> "# LocalSend Protocol v2.2"；"The default multicast group is 224.0.0.0/24 because some Android devices reject any other multicast group."；"Multicast (UDP) Port: 53317, Address: 224.0.0.167"；"HTTP (TCP) Port: 53317"；"When encryption is on (HTTPS), then the fingerprint is the SHA-256 hash of the certificate."

[9] https://help.jianguoyun.com/?p=2064
> "生成新的应用密码后，在支持WebDAV的第三方应用内输入服务器地址、账号和对应的应用密码"；"文件上传大小限制：…默认为 500M"；"免费版用户限制访问频率为每30分钟不超过600次请求。付费用户限制访问频率为每30分钟不超过1500次请求。"；"单次请求文件数(包含文件和文件夹)为750个，支持分多页多次加载。"

[10] https://api.github.com/repos/mitchellh/gon （GitHub REST API，2026-11-27 实取）
> `"full_name": "mitchellh/gon", "archived": true, "pushed_at": "2023-10-31T…", "license": {"spdx_id": "MIT"}`

[11] https://thepaper.cn/newsDetail_forward_29313501
> "一旦连接建立，文件会被分成若干小块进行传输，这种方式有利于在网络波动后恢复传输。"；"LocalSend没有中央服务器意味着LocalSend只能用于内网环境传输。"

[12] https://raw.githubusercontent.com/open-meteo/open-meteo/main/README.md
> "No API key required, CORS supported, no ads, no tracking, not even cookies"；"Free for non-commercial use with data under Attribution 4.0 International (CC BY 4.0)"；"API data is offered under the Attribution 4.0 International license (CC BY 4.0)."；"Open-Meteo is open-source under the GNU Affero General Public License Version 3 (AGPLv3)"

[13] https://api.github.com/repos/notify-rs/notify （GitHub REST API，2026-11-27 实取）
> `"full_name": "notify-rs/notify", "language": "Rust", "pushed_at": "2026-11-23T…", "license": null`

[14] https://thepaper.cn/newsDetail_forward_30855065
> "Google 已决定恢复我们 Android 应用的权限，这将使我们能够重新提供完整的文件同步功能。"；"Google 撤销了其应用在 Android 设备上所需的 'All files access' 权限 … Google 出于谨慎考虑，倾向于建议开发者使用更注重隐私保护的访问工具，例如 Storage Access Framework (SAF)。"

[15] https://api.github.com/repos/tauri-apps/tauri （GitHub REST API，2026-11-27 实取）
> `"full_name": "tauri-apps/tauri", "language": "Rust", "stargazers_count": 113259, "pushed_at": "2026-11-27T…", "license": {"spdx_id": "Apache-2.0"}`

[16] https://api.github.com/repos/6tail/lunar-python （GitHub REST API，2026-11-27 实取）
> `"full_name": "6tail/lunar-python", "language": "Python", "stargazers_count": 702, "pushed_at": "2026-11-05T…", "license": {"spdx_id": "MIT"}, "description": "日历、公历(阳历)、农历(阴历、老黄历)…每日宜忌、吉神宜趋凶煞宜忌…胎神方位、冲煞、纳音、星宿…"`

[17] https://api.github.com/repos/LocalSend/LocalSend （GitHub REST API，2026-11-27 实取）
> `"full_name": "localsend/localsend", "language": "Dart", "pushed_at": "2026-11-24T…", "license": {"spdx_id": "Apache-2.0"}`

[18] https://api.github.com/repos/go-vikunja/vikunja ；https://api.github.com/repos/AppFlowy-IO/AppFlowy （2026-11-27 实取）
> `"full_name": "go-vikunja/vikunja", "license": {"spdx_id": "AGPL-3.0"}`；`"full_name": "AppFlowy-IO/AppFlowy", "license": {"spdx_id": "AGPL-3.0"}`

[19] https://api.github.com/repos/SnapDrop/snapdrop ；https://api.github.com/repos/keepsimple1/mdns-sd （2026-11-27 实取）
> `"full_name": "SnapDrop/snapdrop", "stargazers_count": 19712, "pushed_at": "2025-02-10T…", "license": {"spdx_id": "GPL-3.0"}`；`"full_name": "keepsimple1/mdns-sd", "language": "Rust", "pushed_at": "2026-11-27T…", "license": {"spdx_id": "Apache-2.0"}`

[20] https://api.github.com/search/repositories?q=sxtwl （GitHub Search API，2026-11-27 实取）
> `"yuangu/sxtwl_cpp" | C++ | BSD-3-Clause | 寿星天文历的C++实现版本`；`"skydancep/sxtwl" | C++ | None`；`"warmb2009/sxtwl_swig_py" | C++ | None`

[21] https://api.github.com/repos/tokio-rs/axum ; /rusqlite/rusqlite ; /rust-db/refinery ; /tokio-rs/tracing ; /seanmonstar/reqwest ; /snapview/tokio-tungstenite ; /str4d/rage ; /FiloSottile/age ; /create-dmg/create-dmg ; /GothenburgBitFactory/taskwarrior ; /rclone/rclone ; /restic/restic ; /kopia/kopia ; /tus/tusd ; /tus/tus-js-client ; /schollz/croc ; /magic-wormhole/magic-wormhole ; /dtolnay/anyhow ; /dtolnay/thiserror ; /seanmonstar/warp ; /actix/actix-web （均于 2026-11-27 实取，License 见正文 A 档清单）
> 例：`"tokio-rs/axum" → MIT`；`"actix-web" → Apache-2.0`；`"warp" → MIT`；`"rusqlite" → MIT`；`"refinery" → MIT`；`"tracing" → MIT`；`"reqwest" → Apache-2.0`；`"tokio-tungstenite" → MIT`；`"rage" → Apache-2.0`；`"age" → BSD-3-Clause`；`"create-dmg" → MIT`；`"taskwarrior" → MIT`；`"rclone" → MIT`；`"restic" → BSD-2-Clause`；`"kopia" → Apache-2.0`；`"tusd" → MIT`；`"tus-js-client" → MIT`；`"croc" → MIT`；`"magic-wormhole" → MIT`；`"anyhow"/"thiserror" → Apache-2.0`

[22] https://help.jianguoyun.com/?tag=webdav （坚果云帮助中心，WebDAV 服务器地址示例）
> "服务器地址:https://dav.jianguoyun.com/dav/  账户:  密码:(应用密码)"

[23] https://help.jianguoyun.com/?author=2&paged=7 （WPS WebDAV 连接示例）
> "第一行为服务器地址: https://dav.jianguoyun.com/dav …第三行为应用密码:(上面新设置的第三方应用密码不是坚果云账户密码)"

[24] https://help.jianguoyun.com/?author=2&paged=9 （Tampermonkey WebDAV 说明）
> "文件上传大小限制: 当前 WebDAV 客户端和网页端上传大小的限制是一致的,默认为 500M"

[25] https://cpclanding.jianguoyun.com/dropbox （坚果云各版本官方对比页）
> "免费版 … 上传 1G/月;下载 3G/月 … 个人专业版 … 正常使用流量无限制"

[26] https://content.jianguoyun.com/?p=1199/ （坚果云官方流量说明）
> "如果你是坚果云免费版用户,每个月的上传流量1GB､下载流量3GB,当流量耗尽后将无法继续同步"

[27] https://content.officeapi.cn?p=29740/ （企业网盘文件命名及 WebDAV 常见问题）
> "提示'dav.jianguoyun.com 服务器返回service unavailable (503) 以响应PROPFIND /dav的请求' … 此种情况是由于短时间内请求了太多次同步导致的,关闭同步后六小时再重新启用同步即可"；"重命名已同步文件夹 … 对于免费用户来说,这将重新消耗您的上传流量"

