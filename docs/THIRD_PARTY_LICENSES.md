# 第三方许可声明 · 个人工作台

本文件随 `.dmg` 分发，由 `cargo about generate` 生成后手工汇总关键数据署名。
CI 用 `cargo deny check licenses` 卡住 GPL / AGPL / 无 License 依赖。

## 允许的依赖 License

MIT · Apache-2.0 · BSD-2-Clause · BSD-3-Clause · MPL-2.0 · CC0-1.0 · Unicode-DFS-2016 · ISC · Zlib · 0BSD

任何 GPL / AGPL / 无 License 的依赖一律不得进入构建产物。

## 关键数据署名（必须保留）

### Open-Meteo 天气数据 · CC BY 4.0

天气数据来自 Open-Meteo（https://open-meteo.com/），采用 Creative Commons Attribution 4.0 International 许可。
本 App 仅在天气卡展示时标注「Open-Meteo (CC BY 4.0)」署名链接。
服务端软件为 AGPLv3，但本 App 仅通过公开 HTTP API 读取数据，未部署、未修改其服务端代码，不触发 AGPL 义务。

### 宜忌数据由 6tail Lunar（MIT）生成

黄历宜忌数据由 `6tail/lunar-python`（MIT License）在构建期预生成，运行时纯查表，零 Python 依赖。
数据源：https://github.com/6tail/lunar-python
宜忌属民俗数据，不同历书口径不一致；作为可替换资源，不作为真理引擎。

### 设备头像素材来自 OpenMoji · CC BY-SA 4.0

设备头像使用 OpenMoji 彩色表情图形（https://openmoji.org/），采用 CC BY-SA 4.0 许可。
构建期从 npm 包 `openmoji@15.0.0`（https://unpkg.com/openmoji）取 25 枚 SVG，存于 `assets/avatars/` 并随包分发。
本 App 未修改图形本身，仅作等比缩放渲染；如再分发，需保留本署名与相同许可。
每台设备的头像由 `device_id` 的 FNV-1a 哈希稳定映射，不随会话变化。

### 协议与参考实现

- Tauri 2 — Apache-2.0 / MIT
- axum / tokio — MIT
- rusqlite — MIT
- reqwest — MIT / Apache-2.0
- mdns-sd — Apache-2.0 / MIT（局域网自动发现）
- QR 码生成：自包含实现（MIT 算法思路）。v1.1 起二维码入口已移除，代码保留但不再加载。

### 微信式 UI 借鉴（仅借鉴交互与布局，未复制代码）

- LanChat（yxiaojiang/LanChat）— 三栏布局 / 气泡消息 / `#07c160` 配色的参考来源。
- MeshChat / LNChat / WenChat — mDNS 自动发现与点对点会话的参考来源。

## 生成方式

```bash
cargo install cargo-about
cargo about generate about.hbs > docs/THIRD_PARTY_LICENSES.full.md
```

（完整逐依赖清单在 CI 产物中随包附带。）
