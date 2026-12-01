#!/usr/bin/env bash
# 把当前 HEAD 的「干净快照」推到 GitHub。
#
# 为什么不用普通的 `git push`：
#   本地 .git 里有 500M+ 历史（旧版 dmg、大二进制），直接推既慢又可能撞 GitHub 单文件上限。
#   这个脚本只导出**已跟踪的当前文件**（git archive，天然排除 target / dist / .build），
#   在快照目录里做一个提交再推，远程因此是一条干净的线性历史。
#
# 用法：
#   scripts/push_snapshot.sh            正常推送
#   SNAPSHOT_DIR=/tmp/foo scripts/push_snapshot.sh   换快照目录
#
# 前置：本机已配好可写该仓库的 SSH key（见 ~/.ssh/config）。

set -euo pipefail

REMOTE="${REMOTE:-git@github.com:3055sanl-glitch/toolsbox.git}"
SNAP="${SNAPSHOT_DIR:-/tmp/workbench-snapshot}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="$(grep -m1 '^version' Cargo.toml | cut -d'"' -f2)"
SHORT="$(git rev-parse --short HEAD)"
MSG="个人工作台 v${VERSION}（本地 ${SHORT}）"

if [ -n "$(git status --porcelain)" ]; then
  echo "⚠️  工作区有未提交改动，快照只会包含已提交内容（HEAD=${SHORT}）"
fi

echo "== 准备快照目录：$SNAP"
if [ -d "$SNAP/.git" ]; then
  git -C "$SNAP" fetch -q --depth 1 origin main
  git -C "$SNAP" reset -q --hard origin/main
  git -C "$SNAP" clean -q -fd
else
  rm -rf "$SNAP"
  mkdir -p "$SNAP"
  git clone -q --depth 1 "$REMOTE" "$SNAP"
  # 远程还空着的首次克隆会没有 main，补一个空起点
  git -C "$SNAP" checkout -q -B main 2>/dev/null || git -C "$SNAP" checkout -q --orphan main
fi

echo "== 导出 HEAD 到快照目录"
find "$SNAP" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
git archive HEAD | tar -x -C "$SNAP"

echo "== 提交"
git -C "$SNAP" add -A
if git -C "$SNAP" diff --cached --quiet; then
  echo "无变化，跳过推送"
  exit 0
fi
git -C "$SNAP" -c user.name="$(git config user.name || echo workbench)" \
               -c user.email="$(git config user.email || echo workbench@localhost)" \
               commit -q -m "$MSG"

echo "== 推送 → $REMOTE"
git -C "$SNAP" push -q origin main

echo "✅ 已推送：$(git -C "$SNAP" rev-parse --short HEAD)  $MSG"
echo "   文件数：$(git -C "$SNAP" ls-files | wc -l | tr -d ' ')"
