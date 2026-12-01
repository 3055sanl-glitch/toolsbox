# 个人工作台 App · 施工计划包（给 workbudyai）

> 生成时间：2026-11-27 ｜ 交付对象：**workbudyai（AI 编码助手）** ｜ 交付形式：本压缩包
> 一句话：把「想法」翻译成「AI 可以直接开工、且不会跑偏」的施工资料。

---

## 0. 这个包解决什么问题

前三轮把方案从「搭一堆开源服务」收敛成「写一个 App」。本轮再做四件事：

1. **移动端延后**：Android / iOS 本期**不产任何交付物**；后期确定走**原生 App 模式**，已写入 P0–P3 后续规划（`06_`）。
2. **WebDAV 定死坚果云**：不再自建 dufs / Nextcloud，不再用 restic 自动云备；只做「手动点击 → 打一个带时间戳的快照包 → PUT 到坚果云」。
3. **逐功能找可下载借鉴的开源项目**：六个功能 + 工程支撑 + 后期 App + 打包分发，全部给了仓库地址、License、借鉴点、可复用性、坑（`02_`）。
4. **做成可执行的资料包**：含启动提示词、clone 脚本、坚果云探针脚本、黄历生成脚本骨架、数据/API 契约、阶段任务卡、验收清单。

---

## 1. 给 workbudyai 的使用方式（三步）

| 步骤 | 动作 |
|---|---|
| ① | 把本包解压到仓库根目录；先读 `AGENTS.md`（永久约束），再读 `00_给workbudyai的启动提示词.md` 并整段作为首条任务指令粘贴 |
| ② | 让 workbudyai 按 `05_` 的 M0 → M4 顺序开工；**每阶段结束必须逐条跑 `09_验收清单_checklist.md`，未全绿不得进入下一阶段** |
| ③ | 开工前先执行 `bash refs_clone.sh` 与 `python3 jianguoyun_probe.py`（探针结果写进 `refs/jianguoyun-probe.md`），把坚果云的「需核实」项变成已知事实 |

**推荐阅读顺序**：`AGENTS.md` → `00_` → `01_` → `04_`（契约要最早冻结）→ `03_` → `05_` → `02_`（按模块查）→ `06_`/`07_`/`08_`/`09_` → `10_`。

---

## 2. 一页纸速查：功能 → 开源借鉴 → 能否复用

| 功能 / 环节 | 首选可下载借鉴项目 | License | 复用方式 |
|---|---|---|---|
| 桌面壳 + 菜单栏（Intel dmg） | `tauri-apps/tauri` v2 + `tauri-apps/plugins-workspace` | Apache-2.0 / MIT | ✅ 作为依赖 |
| 单进程内嵌 HTTP/WS | `tokio-rs/axum`、`snapview/tokio-tungstenite` | MIT | ✅ 作为依赖 |
| 局域网发现 / 配对 | `localsend/localsend`（`server/`、`cli/`、`CODE_SIGNING.md`）+ `localsend/protocol` v2.2 文档、`keepsimple1/mdns-sd`、二维码 crate | Apache-2.0 / 无 License(只读) | ⚠️ 精读、发现层重写 |
| ① 局域网聊天 | LocalSend 文本通道 + Matrix/Zulip 的「幂等 ID / 单调 seq」不变量 | 只读概念 | ❌ 不引服务端 |
| ② 文件快传 | `tus/tusd` 的 `Upload-Offset` 语义、`schollz/croc`、`magic-wormhole` | MIT | ⚠️ 借协议不引服务 |
| ③ 天气 | Open-Meteo（HTTP GET）、Glance/Homepage 天气卡降级交互 | 数据 CC BY 4.0 / 服务端 AGPLv3 | ✅ 只调 API + 借 UI |
| ④ 黄历宜忌 | `6tail/lunar-python`（及 6tail 全家桶、`tyme4ts`） | **MIT** | ✅ 构建期生成静态 JSON |
| ④ 黄历（排除） | `cnlunar` / `pyLunarCalendar` | **GPL-3.0** | ❌ 仅交叉验证，禁止进产物 |
| ⑤ 待办事项 | `GothenburgBitFactory/taskwarrior`（数据模型） | MIT | ⚠️ 借模型不借代码 |
| ⑥ 手动备份 | SQLite `VACUUM INTO`、`restic` 的 manifest 设计、`str4d/rage` 加密、`rclone/rclone` 的 `backend/webdav` | BSD-2 / Apache-2.0 / MIT | ⚠️ 借思想，运行时自己写 |
| Intel 打包 / 签名 / 公证 | `create-dmg/create-dmg`、Apple `xcrun notarytool` + `stapler` | MIT / Apple 工具链 | ✅ 直接用 |
| 后期原生 App（P1 起） | `localsend/localsend`（Flutter+Rust 组织）、Tauri Mobile 插件矩阵、KDE Connect / DAVx⁵（只读） | 混合 | ⚠️ 分阶段，见 `06_` |

> 完整表格、每模块候选项目详解、License 三档分级、clone 清单与排除清单见 `02_开源借鉴清单.md`。

---

## 3. 硬约束（AI 不得自行推翻）

1. **单一交付物**：一个 `x86_64-apple-darwin` 的 `.dmg`；Mac 单进程内嵌 axum，不引入第二个进程 / Docker / Redis / Postgres。
2. **数据只放 Mac 本地**：SQLite + 普通目录，全部格式可搬走；`~/Workbench/` 之外不产生不可搬走的状态。
3. **零公网入站、零端口映射**：出站只允许两件事——取天气、手动备份写坚果云 WebDAV。
4. **本期不做 Android / iOS**：不写移动端 App、不申请移动权限、不做推送。Mac 内嵌的响应式页仅用于本机调试与局域网临时访问，**不是移动端产品**。
5. **WebDAV 目标 = 坚果云**：`https://dav.jianguoyun.com/dav/`，账号 = 注册邮箱，密码 = 应用密码（存 Keychain，不进配置文件、不进备份包）。
6. **备份必须手动点击**：只写追加、带时间戳、永不覆盖、永不远端删除；不做定时 / 自动 / 增量仓库。
7. **闭源可分发**：任何 GPL / AGPL / 无 License 的代码不得进构建产物；CI 用 `cargo deny` 卡住。
8. **协议今天冻结**：所有 `/api` 返回纯 JSON、`Bearer` 认证、WS 帧带 `v`、上传用 tus 语义——为后期原生 App 留路，服务端届时零改动。

元规则：有人（含 AI）提议「业界通常还会加 X」，先问三句——**是否引入第二个进程？是否需要公网？是否在 `~/Workbench/` 之外产生不可搬走的状态？** 三问有一答「是」，就不加。

---

## 4. 文件索引

| 文件 | 作用 |
|---|---|
| `AGENTS.md` | 仓库级永久约束与工程规范（技术栈、目录、命名、日志、错误、测试、CI、License） |
| `00_给workbudyai的启动提示词.md` | 可直接粘贴的首条任务指令：先读什么、开工顺序、交付物、验收方式 |
| `01_产品定义与架构.md` | 收敛后的产品定义、分层架构、六模块规格、技术栈选型 |
| `02_开源借鉴清单.md` | **全功能开源借鉴深度清单**（含 4 张图、`figures/`、clone 清单、License 分级、排除清单、最小 5 仓库组合） |
| `03_坚果云WebDAV接入与备份规格.md` | 官方核实参数、8 项探针、九步备份流水线、500MB 分卷策略、错误码 |
| `04_数据契约与API规格.md` | SQLite DDL、HTTP/WS 端点、JSON 帧格式、manifest、错误码、契约五条 |
| `05_开发路线M0-M4与验收.md` | 五阶段任务卡（输入 / 产出 / 验收 / 禁止）、测试用例清单 |
| `06_后期移动端App规划.md` | P0–P3 路线、Tauri Mobile vs Flutter、双端权限清单、迁移条件 |
| `07_Intel打包签名与分发.md` | x86_64 target、CI runner、Gatekeeper、公证、发版验证六步 |
| `08_风险_待决_排除清单.md` | 风险登记表、开工前待决项、显式不做清单 |
| `09_验收清单_checklist.md` | 可逐项勾选的总验收表（AI 每阶段结束必须贴出勾选结果） |
| `10_参考来源.md` | 官方文档 / 仓库链接汇总与核对说明 |
| `refs_clone.sh` | 一键拉取只读参考资料区（已修正路径嵌套问题） |
| `jianguoyun_probe.py` | 坚果云 8 项兼容性探针（环境变量注入凭据，不发多余请求） |
| `gen_almanac.py` | 构建期用 MIT 库生成 1901–2100 宜忌 JSON 的脚本骨架 |
| `figures/*.png` | License 分级 / 坚果云配额 / 备份链路 / 原生阶段能力四张图 |
| `_上一版产品定义_仅作对照.md` | 上一轮文档，**仅作变更对照，不要按它施工**（其中手机端与 WebDAV 描述已过时） |

---

## 5. 核对与免责

- 所有 GitHub License / 语言 / 推送时间为 **2026-11-27** 通过 GitHub REST API 实取；Apple、坚果云、SQLite、Open-Meteo 事实取自官方页面原文。
- 报告中标注「**需核实**」的项目（Android 17 权限常量、坚果云 MKCOL/Range/ETag/429、`notify` crate License、部分 UI 项目 License）**不得由 AI 猜测补全**，必须探针或查官方原文后写回。
- License 分级与「GPL 冲突」段落是工程判断，不是法律意见；若日后收费分发，建议请律师复核。
- 坚果云免费版配额、CI runner 标签、Apple 对 Intel 的支持窗口都会变，施工当天请复查 `10_参考来源.md` 中的官方页面。
