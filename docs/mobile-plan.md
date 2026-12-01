# 06 · 后期移动端 App 规划（本期不施工，仅冻结接口）

> 用户决策：**Android / iOS 本期都不做；后期采用 App（原生）模式**。本文件是后续规划，M0–M4 阶段**不得据此写任何移动代码**。
> 本期唯一任务：把 `04_` 的 JSON 契约冻结干净，让 P1 换壳时服务端零改动。

---

## 1. 分期总览

| 阶段 | 交付物 | 客户端形态 | 服务端改动 | 退出条件 |
|---|---|---|---|---|
| **P0（本期）** | Intel `.dmg` | Mac 窗口 + 调试用响应式 Web 页 | — | 六功能全绿、备份到坚果云并 GET 回执成功；**契约冻结** |
| **P1** | iOS / Android 壳（内部可用） | Tauri Mobile 复用前端 | **0 行** | 两端真机跑完 P0 的全部验收项；前端复用率 >90% |
| **P2** | 原生能力补齐 | Kotlin / Swift 原生模块 | 仅可选补漏 | 后台/文件/权限/本地通知按平台语义工作 |
| **P3** | 双端发布 | 商店包 | 0 行 | 通过审核与真机兼容矩阵 |

**命名澄清**：P0 的「手机浏览器页」只是调试与临时访问通道，不视为移动端产品；P1 起才叫 App。用户已明确后期走**原生 App 模式**，因此 P1 的 Tauri Mobile 是「低成本验证壳」，若验证不过则 P2 转 Flutter 或纯原生——顺序是「先 proving 再投入」，不提前押注。

---

## 2. 技术选型：先看插件矩阵，不要打口水战

Tauri 官方插件矩阵给出的事实最有价值：

| 能力 | iOS / Android | 结论 |
|---|---|---|
| `sql` / `upload` / `http` / `websocket` / `notification` / `log` / `store` / `clipboard-manager` / `deep-link` / `barcode-scanner` | ✅ | 四件核心事（SQLite、分块上传、WS、通知）在 Tauri Mobile 里不用重写 |
| `autostart` / `updater` / `window-state` / `positioner` / `single-instance` | ❌ | **这恰好圈出必须写 Kotlin/Swift 原生代码的范围**：后台保活、自启动、窗口管理 |

因此：

- **P1 用 Tauri Mobile 复前端**，只重写三个平台桥：选目录、Keychain/Keystore、通知权限。
- **P2 在真正需要原生能力处写 Kotlin/Swift**，不要全盘 Flutter 重写。
- **Flutter 的唯一优势**是 LocalSend（Dart + Rust，Apache-2.0）已证明跨平台可行，且 `packages/` 有可借的局域网发现/传输代码；代价是六功能前端用 Dart 重写一遍。**只有当 P2 验证 Tauri Mobile 在 iOS 后台网络上确实不够时**，才考虑用 Flutter 或纯原生重写**网络层**，前端保留。

---

## 3. 本期必须冻结的契约（P1 零改动的前提）

来自 `04_` 第 1 节，再列一次以免遗漏：

1. 所有 `/api/*` 返回**纯 JSON**，业务数据不走 Tauri `invoke`。
2. 认证 `Authorization: Bearer <token>`（WS 用 `?token=`，因浏览器 WebSocket 不能自定义头；原生端统一用 header 亦可，服务端两者都收）。
3. 上传用 tus 语义，`Upload-Offset` **服务端权威**；`URLSession` / OkHttp 可直接实现。
4. WS 帧带 `v: 1`，未知版本明确报错而非静默忽略。
5. 除 `/pair` 提示页外**不返回 HTML**。
6. 断开重连带本地 `last_seq`，服务端按 `after_seq` 补漏——**这就是 iOS 回前台补消息的机制，产品语义无需改**。

建议把 WS 帧与上传协议抽成独立 `protocol` crate，Mac 端与未来原生端共用类型定义（Kotlin/Swift 手写镜像模型）。

---

## 4. iOS 侧权限与能力边界

**Info.plist 必备项**

```xml
<key>NSLocalNetworkUsageDescription</key>
<string>用于连接同一 Wi-Fi 下的个人工作台 Mac，进行聊天、文件传输与备份状态查看。</string>
<key>NSBonjourServices</key>
<array>
  <string>_workbench._tcp</string>
</array>
```

- Apple 官方：`NSLocalNetworkUsageDescription` 自 **iOS 14.0 / iPadOS 14.0 / macOS 11.0 / visionOS 1.0** 起适用，**任何直接或间接使用本地网络的 App 都必须包含**，含 Bonjour、基于 Bonjour 的服务、到本地主机的直接单播/组播连接。
- `NSBonjourServices` 白名单不写，系统弹窗里的服务名会不完整、用户更容易拒绝。
- 首次本地网络操作会自动弹权限；**一旦被拒，用户必须去系统设置手动打开**——App 必须在连接失败时给出明确引导文案与跳转按钮，否则用户会以为 App 坏了。
- 若自写原始多播（Dart `multicast_dns` 等），需额外申请 `com.apple.developer.networking.multicast` entitlement；优先走系统 Bonjour 解析器避免这一层。
- **后台是最大硬约束**：切后台后 WebView/App 网络被挂起，WS 必断；`beginBackgroundTask` 只能争取约 30 秒，`voip`/`audio` 后台模式审核风险高且本场景不适用。**诚实结论：iOS 端做不到后台常驻收消息**，只能「回前台立即重连 + `after_seq` 补漏」。设置页必须写清这一点。
- 文件保存走 `UIDocumentPicker` 导出 / 文件提供器，**不要**申请全盘访问。

---

## 5. Android 侧权限与能力边界

- **Android 17 / targetSdk 37** 起引入「本地网络保护」：App 不能再未经同意扫描家庭 Wi-Fi。已知第三方汇总口径为新增 `ACCESS_LOCAL_NETWORK` 运行时权限（属 `NEARBY_DEVICES` 组），未授权时 **TCP 连接超时、UDP 返回 `EPERM`**；targetSdk 低于 37 时不要提前声明该权限。
- ⚠️ **权限常量名、targetSdk 对应关系、失败症状三项标注「需核实」**：施工前（P1 动手前）用一台 Android 17 真机跑一个 20 行探针 App，把结论写进 `docs/android-lan-permission.md`，不要凭第三方文章补全。
- **为什么值得较真**：若症状是「TCP 静默超时」而非「立即拒绝」，App 层超时必须显著缩短，且必须区分「没权限」与「Mac 关机/合盖」——前者引导授权，后者提示检查 Mac，两者用户引导完全不同。
- **后台保活**：可用 `ForegroundService` + 持续通知实现真正长连，代价是常驻一条通知；建议做成用户可开关、**默认关**。国内 ROM（华为/小米/OPPO/vivo）省电策略会杀前台服务，P3 需逐家实测白名单引导。
- 文件写入走 **Storage Access Framework (SAF)**，不申请「所有文件访问」权限——Nextcloud 官方 Android 客户端曾因该权限被 Google 撤销、数月后才恢复，这是上架风险的前车之鉴。

---

## 6. 可下载借鉴的开源项目（后期才用）

| 项目 | License | 看什么 | 能否复用代码 |
|---|---|---|---|
| `localsend/localsend` | Apache-2.0 | Flutter+Rust FFI 组织、`rust-toolchain.toml`、多平台构建脚本、`CODE_SIGNING.md`、LAN 设备首次信任交互 | ⚠️ 可借构建/签名脚本与协议理解，业务逻辑不搬 |
| `tauri-apps/plugins-workspace` | Apache-2.0 / MIT | README 的**平台支持矩阵**（决定 P1 可行性） | ✅ 作为依赖 |
| `KDE/kdeconnect-android` | **GPL-2.0** | LAN 设备「首次信任」交互、后台保活策略；iOS 无官方客户端这一事实本身即信息 | ❌ 一行代码都不能复制 |
| `bitfireAT/davx5-ose` | **GPL-3.0** | WebDAV 认证流程、后台同步调度、账户管理（它做 CalDAV/CardDAV，**不是文件同步**） | ❌ 只读 |
| Nextcloud 官方 Android/iOS App | 需核实 | 大文件上传、SAF、iOS 后台上传窗口的交互参考 | ❌ 只读 |
| RustDesk | 非标准 / 商业条款（需核实） | 仅「局域网直连打洞」思路 | ❌ 明确不做远控与穿透 |

> 完整候选表、License 三档分级、clone 命令见 `02_` 第十二章与 clone 清单。

---

## 7. 推送的现实边界（不要提前立项）

真·远程推送（APNs / FCM）需要公网服务端中继，而本产品**零公网入站、无服务端账号体系**。因此 P2 的现实方案是：**本地通知 + 回前台同步**。若将来确实要远程推送，必须单独立项引入一个极简中继，那已经越出当前硬约束，须重新决策，不得由 AI 在 P1「顺手加上」。

---

## 8. 每阶段退出条件（可验收）

- **P1**：iOS 与 Android 真机都能完成 P0 的六项验收（配对、聊天、200MB 断点续传、天气断网降级、黄历离线、待办同步）；`git diff src-tauri/` 为空（服务端零改动）。
- **P2**：iOS 回前台 3 秒内重连并补齐遗漏消息；Android 前台服务开/关两种状态行为符合预期；两端文件导出走系统选择器成功；权限被拒时引导文案可见。
- **P3**：`NSLocalNetworkUsageDescription` 审核说明文案与演示视频就绪；Android 主流 ROM 后台白名单引导实测；不承担「后台常驻收消息」的承诺（已在设置页明示）。

---

## 9. 什么情况下改路线

| 信号 | 调整 |
|---|---|
| Tauri Mobile 在 iOS 后台网络验证不过 | 只重写网络层（Flutter 或 Swift），前端保留；不整体重写 |
| 需要远程推送 | 单独立项评估中继，重新审视「零公网入站」硬约束 |
| 需要多人 / 账号 | 架构变更（身份与权限），不再是「个人工作台」，须回到产品定义阶段 |
| 用户把主设备换成 Apple Silicon Mac | 出 universal 或 arm64 包；但 `x86_64` 仍保留到 Intel 维护窗口结束（见 `07_`） |
| 坚果云配额长期不够 | 先清理 `Files/` 或升级专业版，**不改备份语义、不换 WebDAV 目标** |

---

## 10. 本期禁止清单（防止 AI 提前施工）

写任何 Kotlin/Swift/Dart 代码 · 申请 iOS/Android 权限 · 接 APNs/FCM · 引入 Flutter / KMP / RN · `tauri mobile init` · 为移动端改服务端契约 · 在 P0 页面里加「安装 App」引导。

**本期 P0 的工期应 100% 花在把六项功能做对上，架构上的准备只需要「契约干净」这一件事。**
