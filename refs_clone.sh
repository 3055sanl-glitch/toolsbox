#!/usr/bin/env bash
# refs_clone.sh —— 建立「只读参考区」，供 workbudyai 下载借鉴开源项目
#
# 用法：在项目仓库根目录执行  bash refs_clone.sh
# 注意：本脚本【只在仓库根】创建 refs/，不要先 cd refs（旧版清单有路径嵌套 bug，此处已修正）。
# 总原则：refs/ 不进 Cargo.toml、不进 Xcode 工程、不进 CI；只读，不链接，不编译。
# 参考来源与 License 判定见 02_开源借鉴清单.md / 10_参考来源.md；核对时间 2026-11-27。

set -euo pipefail

ROOT="$(pwd)"
REFS="$ROOT/refs"
mkdir -p "$REFS"

clone() {  # clone <url> <dir> <memo>
  local url="$1" dir="$2" memo="$3"
  if [ -d "$REFS/$dir/.git" ]; then
    echo "== skip (exists): $dir"
  else
    echo "== clone: $dir  <- $url"
    git clone --depth 1 "$url" "$REFS/$dir" || { echo "!! clone failed: $dir"; return 1; }
  fi
  printf '%s\t%s\t%s\n' "$dir" "$url" "$memo" >> "$REFS/INDEX.tsv"
}

: > "$REFS/INDEX.tsv"

# ---------- 1. 桌面壳与菜单栏 ----------
clone https://github.com/tauri-apps/tauri.git tauri \
  "Apache-2.0/MIT；精读 crates/tauri/src/tray/、examples/ 托盘示例、tauri.conf.json 的 trayIcon 段"
clone https://github.com/tauri-apps/plugins-workspace.git tauri-plugins \
  "精读 README 平台支持矩阵 + plugins/{notification,autostart,sql,upload}/permissions/"

# ---------- 2&3. 协议、发现、全链路参照（最重要） ----------
clone https://github.com/localsend/localsend.git localsend \
  "Apache-2.0；精读 server/、cli/、rust-toolchain.toml、Cargo.toml、CODE_SIGNING.md、support/；不要读 app/ Flutter UI"
clone https://github.com/localsend/protocol.git localsend-protocol \
  "无 LICENSE 字段 → 只读 README（Protocol v2.2），禁止复制文本或代码"
clone https://github.com/keepsimple1/mdns-sd.git mdns-sd \
  "Apache-2.0；精读 examples/ 与 src/service_info.rs（仅 Mac 侧广播）"
clone https://github.com/kennytm/qrcode-rust.git qrcode-rust \
  "MIT（归属需核实）；只读 PNG 渲染示例，或改用前端 npm 包"

# ---------- 5. 文件快传 / 断点续传 ----------
clone https://github.com/tus/tusd.git tusd \
  "MIT；精读 pkg/handler/ 的 Upload-Offset/PATCH 语义；只借协议，不部署 Go 服务"
clone https://github.com/schollz/croc.git croc \
  "MIT；读本地发现 + 密码学配对那一层（体验参考）"
clone https://github.com/syncthing/syncthing.git syncthing \
  "MPL-2.0；只读 lib/ 块哈希与版本策略，读完即标记只读，绝不引入（违反不做自动同步）"

# ---------- 6. 天气（不 clone 服务端，只调 HTTP） ----------
echo "== weather: Open-Meteo 只调 API，不 clone（服务端 AGPLv3，代码不得进工程）"
echo "   实测：curl -s 'https://api.open-meteo.com/v1/forecast?latitude=29.65&longitude=91.14&current=temperature_2m,weather_code&timezone=auto'"

# ---------- 7. 黄历（严格隔离） ----------
clone https://github.com/6tail/lunar-python.git lunar-python \
  "MIT ✅；唯一需要在构建期运行的仓库 → tools/gen_almanac.py 产出静态 JSON"
clone https://github.com/6tail/tyme4ts.git tyme4ts \
  "MIT ✅；只读 README 与类型定义，半小时内决定是否改用做生成器"
clone https://github.com/OPN48/cnlunar.git cnlunar-gpl-DO-NOT-USE \
  "GPL-3.0 ⛔ 仅抽 100 天交叉验证；禁止任何 import / 链接 / 复制"

# ---------- 8. 待办（只借数据模型） ----------
clone https://github.com/GothenburgBitFactory/taskwarrior.git taskwarrior \
  "MIT；只读 src/Task.cpp 与 taskchampion/ 的字段与状态语义"
echo "== todos: vikunja / AppFlowy (AGPL-3.0) 不 clone；Focalboard / Super Productivity 仅看截图"

# ---------- 9. 备份 / WebDAV（只借思想与兼容清单） ----------
clone https://github.com/rclone/rclone.git rclone \
  "MIT；精读 backend/webdav/ 的 vendor 兼容开关清单"
clone https://github.com/restic/restic.git restic \
  "BSD-2-Clause；只读 doc/design.rst 的 manifest/snapshot 设计，不引入运行时"
clone https://github.com/str4d/rage.git rage \
  "Apache-2.0；只读口令加密 API（可选加密功能用）"
echo "== backup: gon 已归档(2023-10-31)、Duplicati/Borg License NOASSERTION → 不 clone"

# ---------- 10. 打包分发 ----------
clone https://github.com/create-dmg/create-dmg.git create-dmg \
  "MIT；读脚本里 AppleScript 拖拽布局段，CI 后处理用"
echo "== packaging: appdmg / electron-builder 与 Tauri 不匹配 → 不 clone"

# ---------- 11. 工程支撑：全部走 crates.io，无需 clone ----------
echo "== crates: rusqlite / refinery / tracing / anyhow / thiserror / reqwest / sha2 / serde / tauri-plugin-*"
echo "   notify crate License 未核实 → 用「上传完成广播 + 5s 轮询 mtime」替代"

# ---------- 12. 后期原生（P1 才用，本期只读） ----------
clone https://github.com/KDE/kdeconnect-android.git kdeconnect-android \
  "GPL-2.0 ⛔ 只读：LAN 首次信任与后台保活；iOS 无官方客户端"
clone https://github.com/bitfireAT/davx5-ose.git davx5-ose \
  "GPL-3.0 ⛔ 只读：WebDAV 认证与账户管理（它做 CalDAV/CardDAV，不是文件同步）"

# ---------- 收尾：只读标记 + .gitignore ----------
for d in cnlunar-gpl-DO-NOT-USE syncthing localsend-protocol kdeconnect-android davx5-ose; do
  if [ -d "$REFS/$d" ]; then
    rm -rf "$REFS/$d/.git"
    cat > "$REFS/$d/READ_ONLY_DO_NOT_LINK.txt" <<'EOF'
只读参考。禁止：import / 链接 / 复制代码 / 进 Cargo.toml / 进构建产物。
理由见 02_开源借鉴清单.md 的 License 风险分级章。
核对时间：2026-11-27
EOF
  fi
done

if ! grep -qx 'refs/' "$ROOT/.gitignore" 2>/dev/null; then
  printf '\n# 只读参考区（不进依赖、不进 CI、不进构建产物）\nrefs/\nrefs/**\n' >> "$ROOT/.gitignore"
fi

cat > "$REFS/README.md" <<'EOF'
# refs/ 只读参考区

- 抓取日期：见本文件生成时间与各目录 INDEX.tsv。
- 来源与「只看什么」：见 `INDEX.tsv` 第三列。
- 三类用法：
  ① 只读 README/文档（tauri、tyme4ts、taskwarrior、create-dmg、restic、davx5-ose、kdeconnect-android、syncthing）；
  ② 精读具体文件（localsend/{server,cli,CODE_SIGNING.md}、localsend-protocol/README.md、rclone/backend/webdav/、lunar-python 的 LunarDay 与常量表、mdns-sd/examples/）；
  ③ 唯一需要「运行」的：lunar-python → `tools/gen_almanac.py`（构建期，产物是 JSON，运行期无痕）。
- 凡不在 ②③ 之列，读完即可 `rm -rf`。
- `refs/` 已进 .gitignore；不得出现在 Cargo.toml、Xcode 工程或 CI 中。
- 带 `READ_ONLY_DO_NOT_LINK.txt` 的目录：禁止任何形式的代码复用。
EOF

echo ""
echo "== done. refs/ 内容："
du -sh "$REFS"/* 2>/dev/null | sort -h | tail -20
echo ""
echo "下一步："
echo "  1) 把 02_ 的 clone 清单与 INDEX.tsv 对照一遍"
echo "  2) 执行 python3 jianguoyun_probe.py（凭据走环境变量）"
echo "  3) 执行 python3 gen_almanac.py（先 pip install lunar_python）"
