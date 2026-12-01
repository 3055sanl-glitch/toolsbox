# 07 · Intel x86_64 打包、签名与分发

> ## v2.0 现行做法（2026-11-27 深夜，SwiftUI 重构后）
>
> Tauri 已移除（`main.rs` / `tauri.conf.json` / `src-frontend` 全部删除），打包改为一条脚本：
>
> ```bash
> bash scripts/build_swift_app.sh debug     # 或 release
> ```
>
> 流程：`swift build --disable-sandbox` + `cargo build --bin server`
> → 组装 `个人工作台.app`（`Contents/MacOS/个人工作台` + `Contents/MacOS/workbench-server`
> + `Contents/Resources/almanac/`）→ `codesign --sign -`（ad-hoc）→ `hdiutil create` 生成 dmg（含 Applications 软链）。
>
> 产物：`dist/个人工作台.app`、`dist/个人工作台_0.2.0_x64.dmg`（约 17MB，`hdiutil verify` VALID）。
> dmg 卷名与 App 名一致；`Info.plist` 含 `NSLocalNetworkUsageDescription` + `NSBonjourServices`（`_workbench._tcp`），
> 供 macOS 本地网络权限弹窗使用。
>
> **黄历数据路径**：源在仓库 `assets/almanac/`，打包复制到 `Contents/Resources/almanac/`；
> 后端按 `WORKBENCH_ALMANAC_DIR → ~/Workbench/almanac → bundle Resources → 开发目录` 四级查找，
> 首次启动由 `almanac::ensure_almanac()` 复制到 `~/Workbench/almanac/`（避开只读 bundle 与 CWD 依赖）。
>
> 以下 1–8 节为 Tauri 时期的原始施工记录，保留作背景参考；其中 `cargo tauri build`、
> `tauri.conf.json`、`bundle.licenseFile` 等命令已被上面的脚本取代。

> **本地施工记录（2026-11-27）**：Tauri 2.12 内置 `bundle_dmg.sh` 在本机 macOS 上有两个环境坑：
> ① `grep -E --color=never` 触发 BSD grep「brackets not balanced」，导致找不到中间镜像；
> ② 即使修好 ①，AppleScript Finder 美化在沙箱环境下报权限违例（-10004）。
> 解决：patch 生成的脚本去掉 `--color=never`，并用 `--skip-jenkins` 跳过 Finder 美化。
> 已成功产出并校验 `dist/个人工作台_0.1.0_x64.dmg`（13MB，x86_64，hdiutil verify VALID）。
> CI（macos-15-intel，非沙箱）不受此问题影响；本地复现按上述两步即可。


> 目标 triple 固定 `x86_64-apple-darwin`。核对时间 2026-11-27。本章是 M0 / M4 的施工依据。

---

## 1. 最紧急的一条：CI runner 标签今天就得改

GitHub 官方 runner-images 表当前列出的 x64 macOS 标签为 `macos-15-intel`、`macos-26-intel`、`macos-15-large`、`macos-26-large`；**macOS 14 镜像已于 2026-11-02 从 GitHub Actions 退役**（Azure DevOps 侧延到 2026-11-23）。网上大量 Tauri / Electron 教程仍写 `macos-13`，今天跑会直接报「no runner found」。

```yaml
# .github/workflows/release.yml（骨架）
jobs:
  build-intel:
    runs-on: macos-15-intel          # ← 不要写 macos-13 / macos-14
    steps:
      - uses: actions/checkout@v4
      - run: rustup target add x86_64-apple-darwin
      - run: cargo deny check licenses
      - run: cargo test --target x86_64-apple-darwin
      - run: npx tauri build --target x86_64-apple-darwin
      # 产物：target/x86_64-apple-darwin/release/bundle/dmg/
  guard-arm64:                       # 只做「至少能编译」守卫，发布件只取 x64
    runs-on: macos-latest
    steps:
      - run: cargo check --target aarch64-apple-darwin
```

**不要交叉编译**：在 Apple Silicon runner 上编 x86_64 时，SQLite bundled、`ring`（若走 rustls）等 C/汇编依赖常需手动指定 `SDKROOT` / `CC` / `AR`，排查成本高于直接用 x64 runner 的排队时间。

**Intel 交付物的保质期**：多方报道一致指向 Apple 已宣布 **macOS 26 Tahoe 是最后一个支持 Intel Mac 的主版本**，macOS 27 起仅 Apple Silicon；`x86_64-apple-darwin` 的现实维护窗口大约到 2028 年秋。建议：① 最低系统定 macOS 12/13，别把老 Intel 机器排除；② 项目从一开始就保持 Rust 代码架构无关，必要时可低成本出 universal / arm64 包；③ 这件事写进 `08_` 风险登记。

---

## 2. 三条命令出 dmg

```bash
rustup target add x86_64-apple-darwin
npx tauri build --target x86_64-apple-darwin
# 产物 target/x86_64-apple-darwin/release/bundle/dmg/个人工作台_0.1.0_x64.dmg
```

`tauri.conf.json` 关键段：

```json
{
  "bundle": {
    "targets": ["dmg"],
    "icon": ["icons/icon.icns"],
    "licenseFile": "docs/THIRD_PARTY_LICENSES.md",
    "dmg": { "background": "dmg-bg@2x.png", "windowSize": { "width": 660, "height": 400 } }
  }
}
```

- **Tauri 内置 bundler 先够用**；要自定义拖拽布局 / 多语言 README 软链再用 `create-dmg/create-dmg`（MIT，Shell 脚本，CI 里做后处理）。
- dmg 卷名与 App 名保持一致，否则 AppleScript 定位拖拽区域会错位；背景图用 2x retina 尺寸。
- 排除 `appdmg`（Node 生态、与 Tauri 产物耦合麻烦）、`electron-builder`（整个前提是 Electron）。

---

## 3. 两条分发路径必须分叉，别用一套脚本覆盖

### 路径 A：自用 ad-hoc（零成本，推荐先走这条）

```bash
codesign --sign - "/Applications/Workbench.app"     # 或不签
# 用户首次打开被 Gatekeeper 拦时：
xattr -dr com.apple.quarantine /Applications/Workbench.app
```

**关键事实**：**macOS 15 Sequoia 起，Control+点击「打开」的绕过方式已被移除**，对未签名/未公证的 App 只剩命令行这一条路；用户需去「系统设置 → 隐私与安全性」审查或执行上面的 `xattr`。**这条命令必须写进 README 首屏**，否则用户会认为 App 坏了。

### 路径 B：分发公证（需 Apple Developer Program，$99/年）

```bash
# ① 先签内部 Framework / helper，再签外层
codesign --deep --force --options runtime --timestamp \
  --sign "Developer ID Application: <Team>" Workbench.app
# ② 提交公证（凭据放 Keychain，不要写进脚本）
ditto -c -k --keepParent Workbench.app Workbench.zip
xcrun notarytool submit Workbench.zip --keychain-profile "notarytool-password" --wait
# ③ 把 ticket 钉到最终分发物
xcrun stapler staple Workbench.dmg
```

Apple 官方明确：`notarytool submit --wait` 会等到处理完成；公证后应用 `stapler` 把 ticket 附到软件上，让用户离线时 Gatekeeper 也能验证；**zip 能公证但不能 staple**，独立二进制同理。**所以最终分发物必须是 `.dmg`（或 `.pkg`），不能只发 zip**——搞错会导致离线用户打开失败且极难排查。

**排除 `mitchellh/gon`**：该仓库已于 **2023-10-31 归档**，只剩「历史上大家怎么调 notarytool」的阅读价值；新 CI 一律直接写 `xcrun notarytool`。`indygreg/apple-codesign`（`rcodesign`）是纯 Rust 签名实现，理论上能在 Linux 上交叉签名，但公证仍需 Apple ID 凭据与网络，收益有限；本次标注**需核实现状**，仅在「必须在非 Mac CI 出包」时才评估。

---

## 4. 自动更新的取舍

`tauri-plugin-updater` 只支持桌面端（移动端 ❌）。**v1.0 不接**：改为「关于页显示当前版本 + 『检查更新』按钮打开 GitHub Releases 页」。不要半接——updater 需要一对签名密钥与一个返回 JSON 的端点，配错了会把自动更新变成自动故障。

---

## 5. 版本号与合规打包

- 单一真源：`Cargo.toml` 的 version 注入 `tauri.conf.json`，`manifest.app_version` 与设置页都读它，避免三处不一致。
- `cargo about` 生成 `docs/THIRD_PARTY_LICENSES.md`，经 `bundle.licenseFile` 随 dmg 分发；必须含 **Open-Meteo 数据 CC BY 4.0 署名**与 **6tail Lunar (MIT)** 声明。
- CI 跑 `cargo deny check licenses`，允许清单仅 MIT / Apache-2.0 / BSD-2 / BSD-3 / MPL-2.0 / CC0 / Unicode-DFS-2016；GPL / AGPL / 无 License 依赖直接红灯。
- 签名身份走 `APPLE_SIGNING_IDENTITY` / `KEYCHAIN_PROFILE` 环境变量，证书用 artifact 传递，**绝不进仓库**；`notarytool` 用 `--keychain-profile` 而非 `--password`。

---

## 6. 真实 Intel Mac 六步发版验证（最低验收集）

1. 拖入 `/Applications`（清掉 quarantine 或已公证）。
2. 首次启动，菜单栏图标出现、自启生效。
3. 调试浏览器扫码连通（契约端点全通）。
4. 传一个 100MB 文件，校验 SHA-256 与断点续传。
5. 触发一次备份到坚果云，PROPFIND / PUT / GET 回执全绿。
6. 重启 Mac 后再跑一次 3–5，确认数据、状态、配对均持久化。

**任何一步不过，不发版。** 特别注意第 6 步：Mac 合盖/重启会把「服务没起来」「Keychain 取不到密码」「mDNS 名字失效」三类问题一次性暴露。

---

## 7. 常见故障速查

| 现象 | 原因 | 处理 |
|---|---|---|
| CI 报 no runner found | 写了 `macos-13` / `macos-14` | 改 `macos-15-intel` |
| dmg 在 Apple Silicon 上能装、Intel 上报「架构不符」 | 误出 arm64 包 | 显式 `--target x86_64-apple-darwin`，真机 Intel 验 |
| 用户双击提示「无法验证开发者」 | 未签名/未公证 | README 首屏 `xattr` 命令；分发则做公证 |
| 公证成功但离线首次打开仍被拦 | 只发了 zip 或漏了 stapler | 钉到 `.dmg` |
| 拖拽区域错位 | dmg 卷名与 App 名不一致 | 保持一致 |
| 改了 Framework 后签名失效 | 签外层前没签内部 | 先内后外 + `--options runtime --timestamp` |

---

## 8. 待决项（写进 `08_`，开工前确认）

1. 最低 macOS 版本定 12 还是 13（影响可用 API 与老 Intel 覆盖面）。
2. dmg 只自用还是要分发给他人（决定是否需要 Developer ID 年费与公证）。
3. App 名称 / Bundle ID / 卷名（三者保持一致）。
4. 是否出 universal 包（当前硬约束是 Intel，暂不出）。
