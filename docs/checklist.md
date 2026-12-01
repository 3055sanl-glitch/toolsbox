# 09 · 总验收清单（workbudyai 每阶段结束必须逐条贴出勾选结果）

> 用法：复制对应小节到回复里，逐项打勾并附证据（命令输出 / SQL 结果 / HTTP 响应样例 / manifest 片段）。**未全绿不得进入下一阶段。**

---

## 前置 P

- [ ] `refs_clone.sh` 执行完成，`refs/README.md` 记录来源 commit 与抓取日期
- [ ] `refs/` 已进 `.gitignore`，未进 `Cargo.toml` / Xcode 工程 / CI
- [ ] GPL / 只读目录带 `READ_ONLY_DO_NOT_LINK.txt`，`cnlunar` 目录名含 `DO-NOT-USE`
- [ ] `jianguoyun_probe.py` 8 项全部有实测结论，写进 `docs/jianguoyun-probe.md`；总请求 ≤20 次；脚本无 DELETE
- [ ] `gen_almanac.py` 产出 1901–2100 JSON（gzip 约 3–4MB）+ `version.json`；抽 100 天交叉验证完成
- [ ] `04_` 已复制为 `docs/api-contract.md` 并标 `frozen: true`
- [ ] `08_` 待决 D-01…D-15 已勾完（D-02 / D-11 由用户确认）
- [ ] `cargo deny` 允许清单与红灯机制在 CI 生效

## M0 骨架

- [ ] Intel 真机：dmg → 拖入 /Applications → 首次启动 → 菜单栏图标出现
- [ ] Mac 重启后自启且 `/health` 返回 JSON
- [ ] 调试浏览器扫码可开页；无/错 token → 401
- [ ] 重置配对码后旧页面 401、旧 WS 断开
- [ ] 关 Wi-Fi 走蜂窝时 LAN 地址**不可达**
- [ ] `netstat` 无意外 `0.0.0.0` 监听；路由器无端口映射 / UPnP / DMZ
- [ ] CI `runs-on: macos-15-intel`，产物确为 `x86_64-apple-darwin`
- [ ] `cargo deny check licenses` 通过

## M1 数据底座 + 面板

- [ ] 七张表齐；`PRAGMA journal_mode=WAL` 等四项生效
- [ ] 飞行模式下待办与黄历照常可用；天气显示「上次更新于」
- [ ] 两个上下文改待办即时广播；冲突 409 返回当前对象
- [ ] 天气界面有 `Open-Meteo (CC BY 4.0)` 署名链接
- [ ] 黄历显示数据版本；越界 400；构建产物 grep 不到 GPL 代码
- [ ] `sqlite3` 命令行直接读出全部待办
- [ ] 迁移文件纯 SQL、只加不删，已在 `migrations/`

## M2 聊天 + 快传

- [ ] 200MB 传一半断网 → 重连从服务端 offset 续传 → 无重复、无半截文件
- [ ] 篡改一块被拒且 offset 不推进；`complete` 哈希不符 422 且 `.partial` 保留
- [ ] 两上下文消息经 Mac 转发、`seq` 单调、刷新后 `after_seq` 补漏
- [ ] AP 隔离 / 本地网络权限被关时明确报错而非无限转圈
- [ ] 「收到文件」系统通知出现；日志含 init/complete/校验失败/WS 断开（带 client_id）
- [ ] 所有 handler 无 `unwrap()`；错误统一 `{error:{code,message,retryable}}`
- [ ] Rust 集成测试 + Playwright + 直接读 `.sqlite` 三层全绿
- [ ] `cargo deny` 仍全绿

## M3 手动备份

- [ ] 九步流水线全通，WS 推 `backup.progress` 各阶段
- [ ] 连续两次备份 → 坚果云两个带时间戳文件，无覆盖
- [ ] >450MB 自动分卷；每卷独立 PUT + GET；manifest `parts` 完整
- [ ] 恢复演练：干净机器仅凭一个包恢复，记录 RTO
- [ ] 恢复后条目数 / 附件数 / 最新消息时间戳与备份前一致
- [ ] 拔网 / 错应用密码 / >500MB 单文件 → `NETWORK` / `WEBDAV_AUTH` / `WEBDAV_413_TOO_LARGE`，UI 与日志可见
- [ ] 备份包内 grep 不到配对 token 与应用密码（T-12）
- [ ] 单卷一次备份总请求 ≤5（正常 3 次）；路由器侧云→家入站 = 0
- [ ] 面板「距上次备份 N 天」三级配色正确；重启后仍正确；`failed` 红字带错误码
- [ ] 本地 `Backups/` 保留 N 份生效；**无任何远端删除入口**
- [ ] 删掉家里一个文件，坚果云副本仍可取回

## M4 打磨与分发

- [ ] 一台无开发工具的 Intel Mac 按 README 装好并跑完 M1–M3 全链路
- [ ] 未公证包在 macOS 15+ 按 README 一行命令可打开
- [ ] 公证包离线首次打开不被 Gatekeeper 拦（已 `stapler staple` 到 `.dmg`）
- [ ] `THIRD_PARTY_LICENSES.md` 随 dmg 分发，含 CC BY 4.0 署名与 6tail MIT 声明
- [ ] `cargo deny` / `cargo clippy` / 三层测试在 CI 全绿
- [ ] 版本号在 `Cargo.toml` / `tauri.conf.json` / `manifest.app_version` / 设置页四处一致
- [ ] 真实 Intel Mac 六步发版验证全过（含**重启后再跑一次**）
- [ ] README 首屏含 `xattr -dr com.apple.quarantine` 与坚果云应用密码生成路径

## 安全与合规

- [ ] 应用密码只存 Keychain，配置文件 / 日志 / 备份包均无明文
- [ ] 零公网入站、零端口映射；出站仅天气 GET 与坚果云 WebDAV
- [ ] 单一进程、单一交付物；`~/Workbench/` 之外无不可搬走状态
- [ ] 任何 GPL / AGPL / 无 License 代码未进构建产物（人工复核 + `cargo deny`）
- [ ] 本期**无任何** Android / iOS 代码、无 `tauri mobile init`、无移动权限声明、无推送接入

## 契约冻结（为后期 `06_` P1 准备）

- [ ] 所有 `/api/*` 纯 JSON，`Bearer` 认证，WS 帧带 `v`
- [ ] 上传 `Upload-Offset` 服务端权威；除 `/pair` 外不返回 HTML
- [ ] `protocol` crate 已抽出 WS 帧与上传协议类型
- [ ] P0 验收项在未来「不改服务端一行代码」的前提下可复现（自检：`git diff src-tauri/` 为空的演练已做）

---

## 测试用例对照（T-01…T-15 见 `05_` 末节）

- [ ] T-01 ~ T-05（认证、幂等、并发、断点）
- [ ] T-06 ~ T-08（校验、天气降级、黄历边界）
- [ ] T-09 ~ T-13（备份、分卷、凭据、脱敏、恢复）
- [ ] T-14 ~ T-15（网络边界、License 机制）

---

**最终发版判定**：以上全部勾选 + `08_` 待决项全部落定 + 无未处理的「需核实」项影响主链路。
