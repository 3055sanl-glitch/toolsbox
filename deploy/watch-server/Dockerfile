# syntax=docker/dockerfile:1
#
# 一起看 · 房间服务镜像
#
# 构建上下文必须是**仓库根目录**（需要 src-tauri 与 protocol）：
#   docker build -f deploy/watch-server/Dockerfile -t workbench-watch:latest .
# 或者直接在本目录用 compose：docker compose up -d --build

FROM rust:1.83-bookworm AS build
WORKDIR /src

# 先只拷贝清单，把依赖层的缓存留住：改业务代码不会重编全部 crate。
COPY Cargo.toml Cargo.lock* ./
COPY protocol ./protocol
COPY src-tauri/Cargo.toml ./src-tauri/Cargo.toml

RUN mkdir -p src-tauri/src/bin \
    && echo 'fn main() {}' > src-tauri/src/bin/server.rs \
    && echo '' > src-tauri/src/lib.rs \
    && cargo build --release --bin server \
    && rm -rf src-tauri/src target/release/deps/server-* target/release/server*

# 再拷贝真实源码编译
COPY protocol ./protocol
COPY src-tauri ./src-tauri
RUN cargo build --release --bin server

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates tzdata \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build /src/target/release/server /usr/local/bin/workbench-server
ENV WORKBENCH_PORT=8787 \
    RUST_LOG=info
EXPOSE 8787
VOLUME ["/root/Workbench"]
ENTRYPOINT ["/usr/local/bin/workbench-server"]
