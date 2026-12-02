# 一起看 · 房间服务部署说明

「一起看」需要一个小服务来做两件事：

1. `POST /api/watch/create` —— 发一个 6 位房间码；
2. `WS /api/watch/ws?room=CODE` —— 把「片源地址 / 播放 / 暂停 / 进度 / 倍速 / 聊天」广播给房间里的人。

**视频流不经过服务端**：每台设备各自去拉同一个视频地址，服务器只转发几百字节的信令。
所以它对配置要求极低（1 核 512MB 足够），但要求**能保持长连接**（WebSocket）。

---

## 一、先看这一条：你可能不需要部署

只在同一个 Wi-Fi 里用，**不用部署任何东西**：

打开 App → 娱乐 → 一起看 → 点「**开启服务**」。
App 会拉起自带的 `workbench-server`（监听 `127.0.0.1:8787`），局域网地址就在同一张卡上，复制发给同看的人即可。

下面三种方式，只在「不在同一个局域网」「想 7×24 开着房间」时才需要。

---

## 二、Docker（推荐给有服务器的）

本目录的 `Dockerfile` 需要**仓库根目录**作为构建上下文（它要编译 `src-tauri`）。

```bash
# 在仓库根目录执行
docker build -f deploy/watch-server/Dockerfile -t workbench-watch:latest .

docker run -d --name workbench-watch \
  -p 8787:8787 \
  -v workbench-watch-data:/root/Workbench \
  --restart unless-stopped \
  workbench-watch:latest
```

或者直接用 compose（在**本目录**执行）：

```bash
docker compose up -d --build
docker compose logs -f
```

自检：

```bash
curl -s http://127.0.0.1:8787/health
# {"version":"0.6.25"}
```

---

## 三、systemd（自己编译，直接跑二进制）

在服务器上装好 Rust 工具链，然后：

```bash
git clone <仓库地址> workbench
cd workbench
cargo build --release --bin server          # 产物：target/release/server

sudo mkdir -p /opt/workbench /var/lib/workbench
sudo cp target/release/server /opt/workbench/workbench-server
sudo chmod +x /opt/workbench/workbench-server

sudo useradd --system --home /var/lib/workbench --shell /usr/sbin/nologin workbench || true
sudo chown -R workbench:workbench /var/lib/workbench
```

把本目录的 `watch-server.service` 装进去：

```bash
sudo cp deploy/watch-server/watch-server.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now watch-server
systemctl status watch-server --no-pager
```

日志：`journalctl -u watch-server -f`

> 说明：服务把数据放在 `$HOME/Workbench`（SQLite + 上传文件）。上面的 unit 用
> `User=workbench` + `HOME=/var/lib/workbench`，所以数据落在 `/var/lib/workbench/Workbench`，
> 备份就备份这个目录。

---

## 四、反向代理 / HTTPS（跨公网必须）

App 的「服务器」模式填的是 `域名:443` 这类地址。WebSocket 必须一并转发，
Caddy 最省事（自动申请证书、自动处理 `Upgrade`）：

```caddyfile
watch.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

Nginx 等价配置：

```nginx
location / {
    proxy_pass http://127.0.0.1:8787;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Host $host;
    proxy_read_timeout 3600s;      # 房间里长时间不动别被掐断
}
```

> 用 `ws://`（明文）还是 `wss://`：App 会自动按你填的协议拼。公网一定要 `wss`，
> 否则中间的代理/运营商可能把长连接掐掉。

---

## 五、环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `WORKBENCH_PORT` | `8787` | 监听端口 |
| `WORKBENCH_DATA_DIR` | `$HOME/Workbench` | 上传文件的落盘目录（数据库仍在 `$HOME/Workbench`） |
| `RUST_LOG` | `info` | 日志级别，排查时设 `debug` |

---

## 六、客户端怎么连

1. 娱乐 → 一起看 → 顶部切到「**服务器**」；
2. 「服务器地址」填 `watch.example.com:443`（不带 `https://` 也行，带也行）；
3. 想开房的人点「新建房间」，把 6 位房间码发给别人；其他人填码点「加入房间」。

---

## 七、注意

- **房间存在内存里**：服务重启，所有房间失效，客户端会自动退房，重新开一个即可。
- 房间码只是「知道就能进」的短凭据，公网部署时**不要在公开渠道贴房间码**。
- 服务端不存视频、不代理视频，只转发信令与聊天，磁盘占用几乎为零。
- 需要跨设备同步待办/聊天/文件时才要完整的 `workbench-server`；只想一起看，用这套就够。
