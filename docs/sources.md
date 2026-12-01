# 10 · 参考来源与核对说明

> 核对时间：**2026-11-27**。GitHub 仓库的 License / 语言 / 最后推送时间通过 GitHub REST API 当日实取；坚果云、Apple、SQLite、Open-Meteo、GitHub Actions 事实取自官方页面原文。凡未取得一手来源的，正文均标「需核实」，未做推测。
> 完整逐条引文（含原文摘录）见 `02_开源借鉴清单.md` 末尾「引用来源」章。

---

## 1. 坚果云 WebDAV（官方）

| 主题 | 链接 |
|---|---|
| 第三方应用授权 WebDAV 开启方法（应用密码、500MB、600/1500 次、750 条目） | https://jianguoyun.com/s/help/?p=2064 、https://help.jianguoyun.com/?p=2064 |
| 服务器地址示例 `https://dav.jianguoyun.com/dav/` | https://help.jianguoyun.com/?tag=webdav |
| WPS 连接示例（地址 / 账号 / 应用密码，明确「不是账户密码」） | https://help.jianguoyun.com/?author=2&paged=7 |
| Tampermonkey WebDAV 说明（500M 单文件上限） | https://help.jianguoyun.com/?author=2&paged=9 |
| Scanner Pro 连接示例（地址与自动生成文件夹） | https://help.jianguoyun.com/?author=2&paged=2 |
| 各版本对比（免费版上传 1GB/月、下载 3GB/月；付费版流量不限） | https://cpclanding.jianguoyun.com/dropbox |
| 流量/空间查看与耗尽说明 | https://content.jianguoyun.com/?p=1199/ |
| 文件命名及 WebDAV 常见问题（PROPFIND 503 等六小时、重命名重复消耗流量） | https://content.officeapi.cn?p=29740/ |
| Obsidian / Nutstore Sync 大库同步说明（大文件上限 500MB 的旁证） | https://blog.jianguoyun.com/?p=6368 |

> ⚠️ 配额、价格、免费版规则会变，施工当天复查。MKCOL / Range / ETag / 429 / XML 前缀 / 500MB PUT 超时 / 目标子目录 由 `jianguoyun_probe.py` 实测，不以文档推断。

---

## 2. Apple / macOS 分发

| 主题 | 链接 |
|---|---|
| 公证工作流（`notarytool submit --wait`、`stapler`、zip 不能 staple） | https://developer.apple.com/documentation/security/notarizing_macos_software_before_distribution/customizing_the_notarization_workflow |
| `NSLocalNetworkUsageDescription`（iOS 14+/macOS 11+，含 Bonjour 与直接单播/组播） | https://developer.apple.com/documentation/bundleresources/information_property_list/nslocalnetworkusagedescription |
| macOS 15 Sequoia 起移除 Control+点击绕过 Gatekeeper | Apple 安全更新日志（见 `02_` 引文 [8]） |
| Developer ID 签名 + 公证（DMG 为可提交格式） | Apple Developer 文档 / `02_` 引文 [2] |
| Apple 宣布 macOS 26 为最后一个支持 Intel 的主版本 | 媒体报道汇总，见 `02_` 引文 [2]（**二手来源，需以 Apple 官方公告为准**） |

---

## 3. CI / 工具链

| 主题 | 链接 |
|---|---|
| GitHub Actions runner-images（macOS 14 于 2026-11-02 退役；x64 标签 `macos-15-intel` 等） | https://raw.githubusercontent.com/actions/runner-images/main/README.md |
| SQLite Online Backup API / `VACUUM INTO` | https://www.sqlite.org/backup.html |
| Tauri 插件平台支持矩阵（桌面 ✅ / 移动端 ❌） | https://raw.githubusercontent.com/tauri-apps/plugins-workspace/v2/README.md |
| `gon` 已归档 2023-10-31 | https://api.github.com/repos/mitchellh/gon |

---

## 4. 数据源与协议

| 主题 | 链接 |
|---|---|
| Open-Meteo（无 key、CC BY 4.0 署名、非商用免费、服务端 AGPLv3） | https://open-meteo.com/ 、https://raw.githubusercontent.com/open-meteo/open-meteo/main/README.md |
| LocalSend Protocol v2.2（端口 53317、fingerprint、发现与传输） | https://raw.githubusercontent.com/localsend/protocol/main/README.md |
| LocalSend 官网 / 仓库（Apache-2.0、跨平台、离线） | https://localsend.org/zh-CN 、https://github.com/localsend/localsend |
| tus 断点续传协议（`Upload-Offset` / `Upload-Length`） | https://github.com/tus/tusd 、https://github.com/tus/tus-js-client |

---

## 5. 黄历 / 历法

| 项目 | License | 链接 |
|---|---|---|
| `6tail/lunar-python`（首选，构建期生成 JSON） | MIT | https://github.com/6tail/lunar-python 、https://gitee.com/6tail/lunar-python |
| 6tail 全家桶（lunar-java / lunar-javascript / lunar-typescript / lunar-csharp / lunar-go / tyme4ts） | MIT | https://github.com/6tail |
| `cnlunar` / `pyLunarCalendar`（仅交叉验证，**禁止进产物**） | **GPL-3.0** | https://github.com/OPN48/cnlunar 、https://github.com/SBkiller/pyLunarCalendar |
| `yuangu/sxtwl_cpp` | BSD-3-Clause | 见 `02_` 引文 [20]；其余无 License 封装一律排除 |

---

## 6. 主要开源借鉴仓库（`refs_clone.sh` 会拉取）

| 类别 | 仓库 |
|---|---|
| 桌面壳 / 插件 | https://github.com/tauri-apps/tauri 、https://github.com/tauri-apps/plugins-workspace |
| 服务 / 协议 | https://github.com/localsend/localsend 、https://github.com/localsend/protocol 、https://github.com/keepsimple1/mdns-sd 、https://github.com/tokio-rs/axum |
| 传输 | https://github.com/tus/tusd 、https://github.com/schollz/croc 、https://github.com/magic-wormhole/magic-wormhole |
| 备份 / WebDAV | https://github.com/rclone/rclone （`backend/webdav/`）、https://github.com/restic/restic （`doc/design.rst`）、https://github.com/str4d/rage |
| 待办模型 | https://github.com/GothenburgBitFactory/taskwarrior |
| 打包 | https://github.com/create-dmg/create-dmg |
| 后期原生（只读） | https://github.com/KDE/kdeconnect-android （GPL-2.0）、https://github.com/bitfireAT/davx5-ose （GPL-3.0） |

---

## 7. 本地网络权限（后期 P1 用）

| 主题 | 链接 / 状态 |
|---|---|
| iOS 本地网络权限、Bonjour 白名单、首次弹窗 | Apple TN3179 / `NSLocalNetworkUsageDescription` 官方文档（见上） |
| Android 17 本地网络保护 / `ACCESS_LOCAL_NETWORK` | **需核实**：施工前查 developer.android.com 官方 behavior-changes 页并用真机探针确认权限常量、targetSdk 级别、失败症状 |
| 浏览器不能发 mDNS 多播 | 浏览器沙箱限制，见 `02_` 第三章与 `01_` 第 6 节 |
| 小程序/原生 mDNS 能力差异 | https://developers.weixin.qq.com/miniprogram/dev/framework/ability/mDNS.html |

---

## 8. 核对纪律

1. 本包标注「需核实」的项（`08_` 第 4 节汇总）**不得由 AI 凭印象补全**；必须探针实测或查官方原文，并写回 `docs/`。
2. License 分级是工程判断，不是法律意见；收费分发前建议律师复核。
3. 所有 URL 与配额为 2026-11-27 快照；施工当天复查坚果云、Apple、GitHub Actions 官方页面。
4. 若官方口径与本包冲突，**以官方为准并更新本包**，同时在回复里说明变更点。
