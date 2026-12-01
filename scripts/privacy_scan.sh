#!/usr/bin/env bash
# 隐私自检：确认一个目录里的**已跟踪文件**不包含本地数据、密钥、个人路径。
#
# 用途：push_snapshot.sh 在提交前调用；单独跑也可以：
#   scripts/privacy_scan.sh .            # 检查当前仓库
#   scripts/privacy_scan.sh /tmp/snap    # 检查快照目录
#
# 返回：0 = 干净；1 = 命中（会逐条列出）。宁可误报，也不要漏。
set -uo pipefail

DIR="${1:-.}"
cd "$DIR" || { echo "✗ 目录不存在：$DIR"; exit 2; }

if ! git rev-parse --git-dir >/dev/null 2>&1; then
  echo "✗ $DIR 不是 git 仓库"
  exit 2
fi

fail=0
note() { echo "  ✗ $1"; fail=1; }

# ── 1) 文件名：本地数据库 / 登录态 / 密钥 / 打包产物 / 用户目录 ──────────
FILE_PATTERN='(^|/)(\.env[^/]*|\.netrc|id_rsa|id_ed25519|secrets?[^/]*|cookies?[^/]*)$'
FILE_PATTERN="$FILE_PATTERN"'|\.(sqlite3?|sqlite-wal|sqlite-shm|db|db-wal|db-shm|pem|key|p12|pfx|mobileprovision|dmg|zip|cer)$'
FILE_PATTERN="$FILE_PATTERN"'|(^|/)(Workbench|WorkbenchData|Backups|backups|exports|logs|uploads)/'

file_hits="$(git ls-files | grep -Ei "$FILE_PATTERN" 2>/dev/null || true)"
if [ -n "$file_hits" ]; then
  echo "本地数据 / 敏感文件被跟踪："
  while IFS= read -r f; do note "$f"; done <<< "$file_hits"
fi

# ── 2) 文件内容：个人绝对路径、GitHub / 云厂商令牌、私钥、本机用户名 ────
# 要求路径后面还有二级目录：文档里「禁止硬编码本机家目录」那种占位写法
# 不该算命中，真实的本机路径几乎都带下一级目录。
CONTENT_PATTERN='/Users/[A-Za-z0-9._-]{2,}/'
CONTENT_PATTERN="$CONTENT_PATTERN"'|/home/[A-Za-z0-9._-]{2,}/'
CONTENT_PATTERN="$CONTENT_PATTERN"'|github_pat_[A-Za-z0-9_]{20,}'
CONTENT_PATTERN="$CONTENT_PATTERN"'|gh[pousr]_[A-Za-z0-9]{20,}'
CONTENT_PATTERN="$CONTENT_PATTERN"'|AKIA[0-9A-Z]{16}'
CONTENT_PATTERN="$CONTENT_PATTERN"'|BEGIN [A-Z ]*PRIVATE KEY'
CONTENT_PATTERN="$CONTENT_PATTERN"'|sk-[A-Za-z0-9]{20,}'
CONTENT_PATTERN="$CONTENT_PATTERN"'|xox[baprs]-[A-Za-z0-9-]{10,}'
# 本机用户名单独算一条：宁可误报，也不要漏
CONTENT_PATTERN="$CONTENT_PATTERN|$(whoami)"

content_hits="$(git grep -InE "$CONTENT_PATTERN" -- . 2>/dev/null || true)"
if [ -n "$content_hits" ]; then
  echo "文件内容里出现个人信息 / 凭据："
  while IFS= read -r line; do note "$line"; done <<< "$content_hits"
fi

if [ "$fail" -eq 0 ]; then
  echo "✓ 隐私自检通过（$(git ls-files | wc -l | tr -d ' ') 个文件，无本地数据 / 密钥 / 个人路径）"
fi
exit "$fail"
