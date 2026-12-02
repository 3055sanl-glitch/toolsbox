#!/usr/bin/env bash
# 从源码直接跑（开发/自托管都行）：bash run.sh [端口]
set -euo pipefail

PORT="${1:-${WORKBENCH_PORT:-8787}}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

export WORKBENCH_PORT="$PORT"
export RUST_LOG="${RUST_LOG:-info}"

echo "编译一起看服务（release）…"
(cd "$ROOT" && cargo build --release --bin server)

echo "启动：http://0.0.0.0:${PORT}  ·  房间接口 /api/watch/create  ·  健康检查 /health"
exec "$ROOT/target/release/server"
