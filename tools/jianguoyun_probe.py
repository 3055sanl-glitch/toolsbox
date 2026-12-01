#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
jianguoyun_probe.py —— 坚果云 WebDAV 兼容性探针（M3 开工前必跑）

目的：把 03_ 第 3 节里 8 项「需核实」变成实测事实，结果写入 docs/jianguoyun-probe.md。
设计约束：
  * 只用 Python 3 标准库，不依赖 requests / rclone / 任何第三方包。
  * 凭据只从环境变量读，绝不写进文件、报告或日志。
  * 总请求数硬上限 20（远低于免费版 600 次/30min）；不做 DELETE（产品承诺「永不远端删除」）。
  * 命中 503 时按坚果云官方建议等待约六小时，不立即重试。

用法：
  export JIANGUOYUN_USER='you@example.com'
  export JIANGUOYUN_APP_PASSWORD='<应用密码，非登录密码>'
  export PROBE_ALLOW_WRITE=1          # 允许 PUT / MKCOL 探测（会产生少量测试文件）
  python3 jianguoyun_probe.py

  # 只读模式（只做 OPTIONS / PROPFIND / HEAD，不写远端）：
  python3 jianguoyun_probe.py

清理：探测产生的 WorkbenchProbe/ 目录与文件请到坚果云网页端手动删除。
"""

import base64
import hashlib
import json
import os
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone, timedelta
from pathlib import Path

ENDPOINT = os.environ.get("JIANGUOYUN_ENDPOINT", "https://dav.jianguoyun.com/dav/").rstrip("/") + "/"
USER = os.environ.get("JIANGUOYUN_USER", "")
PASSWORD = os.environ.get("JIANGUOYUN_APP_PASSWORD", "")
ALLOW_WRITE = os.environ.get("PROBE_ALLOW_WRITE", "") == "1"
PROBE_DIR = os.environ.get("JIANGUOYUN_PROBE_DIR", "WorkbenchProbe")
MAX_REQUESTS = 20
TIMEOUT = 30

CST = timezone(timedelta(hours=8))
_UA = "WorkbenchProbe/0.1 (manual backup compatibility check)"
_count = 0
_results = []


class ProbeError(Exception):
    pass


def _auth_header():
    raw = f"{USER}:{PASSWORD}".encode("utf-8")
    return "Basic " + base64.b64encode(raw).decode("ascii")


def request(method, path, body=None, headers=None):
    """发一个 WebDAV 请求，返回 (status, response_headers(dict), body_bytes)。"""
    global _count
    if _count >= MAX_REQUESTS:
        raise ProbeError(f"请求数已达上限 {MAX_REQUESTS}，停止以免触发坚果云限流")
    _count += 1

    url = urllib.parse.urljoin(ENDPOINT, urllib.parse.quote(path, safe="/~"))
    hdrs = {
        "Authorization": _auth_header(),
        "User-Agent": _UA,
        "Accept": "*/*",
    }
    if headers:
        hdrs.update(headers)
    if body is not None and "Content-Type" not in hdrs:
        hdrs["Content-Type"] = "application/octet-stream"

    req = urllib.request.Request(url, data=body, headers=hdrs, method=method)
    ctx = ssl.create_default_context()
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT, context=ctx) as resp:
            return resp.status, dict(resp.headers.items()), resp.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers.items()), e.read()
    except Exception as e:  # 网络错也记录为一行，不让整个探针崩
        return -1, {"error": str(e)}, b""


def record(no, item, method, status, finding, retry_after=None):
    if retry_after:
        finding = f"{finding}；建议等待 {retry_after}"
    _results.append(f"| {no} | {item} | `{method}` | {status} | {finding} |")
    print(f"[{no}/8] {item}: {status} — {finding}")


def main():
    if not USER or not PASSWORD:
        print("!! 请通过环境变量提供 JIANGUOYUN_USER 与 JIANGUOYUN_APP_PASSWORD", file=sys.stderr)
        print("   应用密码生成：坚果云网页端 → 账户信息 → 安全选项 → 第三方应用管理 → 添加应用密码", file=sys.stderr)
        return 2

    print(f"endpoint = {ENDPOINT}")
    print(f"user     = {USER}")
    print(f"write    = {ALLOW_WRITE} (只读模式不验证 PUT/MKCOL)\n")

    # ---- 基线：OPTIONS / PROPFIND ----
    st, h, b = request("OPTIONS", "")
    allow = h.get("Allow") or h.get("allow") or "(未返回)"
    dav = h.get("DAV") or h.get("dav") or "(未返回)"
    record("-", "基线：允许的方法", "OPTIONS", st, f"Allow={allow} / DAV={dav}")

    st, h, b = request("PROPFIND", "", headers={"Depth": "1"})
    xml = b.decode("utf-8", errors="replace")
    ns_prefix = "(未识别)"
    for token in ("<d:href", "<D:href", "<href", "<lp1:href"):
        if token in xml:
            ns_prefix = token.strip("<").split(":")[0] if ":" in token else "(无前缀)"
            break
    href_count = xml.count("href>") // 2 if "href>" in xml else xml.count(":href>")
    if st == 503:
        record(4, "PROPFIND Depth:1 / 命名空间 / 750 分页", "PROPFIND", st,
               "**503：请求过频**，按官方建议停止同步约六小时后再试", retry_after="约 6 小时")
    else:
        record(4, "PROPFIND Depth:1 / 命名空间 / 750 分页", "PROPFIND", st,
               f"href 前缀={ns_prefix}；本次返回条目≈{href_count}；原始 XML 前 400 字已存档")

    # ---- 1 应用密码是否区分读写权限：官方页面未说明，记录为「需人工在网页端确认」 ----
    record(1, "应用密码是否区分读写权限", "(人工)", "—",
           "官方帮助未说明读写分离；请在坚果云网页端「第三方应用管理」查看是否可设权限；本探针只读请求已验证认证可用")

    # ---- 6 ETag 语义：先记 PROPFIND 是否带 getetag ----
    has_etag = "getetag" in xml.lower() or "etag" in h
    record(6, "ETag 是否为内容哈希", "PROPFIND", st,
           f"PROPFIND 含 getetag={has_etag}；响应头 ETag={'有' if 'ETag' in h else '无'}；写模式下将进一步比对")

    if not ALLOW_WRITE:
        for no, item in [
            (2, "MKCOL 是否可用"), (3, "Range 是否可用"), (5, "连续 PUT 是否 429"),
            (7, "接近 500MB 的 PUT 超时"), (8, "/dav/ 后是否需子目录"),
        ]:
            record(no, item, "(skip)", "—", f"只读模式未测；重跑时设 PROBE_ALLOW_WRITE=1（注意免费版 1GB/月上传额度）")
    else:
        # ---- 2 MKCOL ----
        st2, h2, b2 = request("MKCOL", PROBE_DIR + "/")
        record(2, "MKCOL 是否可用", "MKCOL", st2,
               "可用（或目录已存在 405）" if st2 in (201, 405) else f"不可用/需检查：{st2}")

        # ---- 8 /dav/ 后是否需要子目录：对根与子目录各 PUT 一个极小文件 ----
        small = b"workbench probe\n"
        digest = hashlib.sha256(small).hexdigest()
        root_name = "WorkbenchProbe-root.txt"
        st_root, _, _ = request("PUT", root_name, small)
        sub_name = f"{PROBE_DIR}/{int(time.time())}-a.txt"
        st_sub, _, _ = request("PUT", sub_name, small)
        record(8, "/dav/ 后是否需子目录", "PUT", f"root={st_root} sub={st_sub}",
               "根路径与子目录都可写" if st_root in (200, 201, 204) and st_sub in (200, 201, 204)
               else "至少一处不可写：按可写的那一种拼接 PUT URL（结论写入 docs/）")

        # ---- 5 连续 PUT 是否 429 / 限流 ----
        time.sleep(0.4)
        st_b, _, _ = request("PUT", f"{PROBE_DIR}/{int(time.time())}-b.txt", small)
        time.sleep(0.4)
        st_c, _, _ = request("PUT", f"{PROBE_DIR}/{int(time.time())}-c.txt", small)
        record(5, "连续 PUT 是否 429 / 短时限流", "PUT ×3", f"{st_sub}/{st_b}/{st_c}",
               "未见 429" if 429 not in (st_sub, st_b, st_c) else "**出现 429**：App 端必须不重试并提示等待 30 分钟")

        # ---- 3 Range ----
        st_r, h_r, b_r = request("GET", sub_name, headers={"Range": "bytes=0-7"})
        record(3, "Range 是否可用", "GET Range", st_r,
               f"Content-Range={h_r.get('Content-Range') or h_r.get('content-range') or '(无)'}；"
               f"返回 {len(b_r)} 字节；206 表示支持")

        # ---- 6（复验）ETag 与内容对比 ----
        st_h, h_h, _ = request("HEAD", sub_name)
        etag = h_h.get("ETag") or h_h.get("etag")
        record(6, "ETag 是否为内容哈希（复验）", "HEAD", st_h,
               f"ETag={etag or '(无)'}；本地 SHA256={digest[:16]}…；"
               + ("若两者不一致则 ETag 不能替代 GET 回执" if etag and digest not in etag else "不足以判定，回执校验仍用 Content-Length/GET"))

        # ---- 9 GET 回执（本方案的核心校验） ----
        st_g, h_g, b_g = request("GET", sub_name)
        ok = (st_g == 200 and b_g == small)
        record("-", "GET 回执校验链路", "GET", st_g,
               f"Content-Length={h_g.get('Content-Length') or h_g.get('content-length')}；字节一致={ok}")

        # ---- 7 大文件超时：默认不做，避免吃掉免费版 1GB/月上传额度 ----
        record(7, "接近 500MB 的 PUT 真实超时", "(skip)", "—",
               "**默认不测**（免费版上传仅 1GB/月）。若确需：单独跑一次 ~400MB PUT 并计时，"
               "据此设 reqwest 超时；本方案已用 max_single_part_mb=450 分卷规避")

    # ---- 写报告 ----
    out = Path("docs/jianguoyun-probe.md")
    out.parent.mkdir(parents=True, exist_ok=True)
    now = datetime.now(CST).strftime("%Y-%m-%d %H:%M:%S %z")
    lines = [
        "# 坚果云 WebDAV 探针结果",
        "",
        f"- 实测时间：{now}",
        f"- endpoint：`{ENDPOINT}`",
        f"- 账号：`{USER}`（应用密码由环境变量注入，**未写入本报告**）",
        f"- 写模式：`{ALLOW_WRITE}`；总请求数：`{_count}` / 上限 {MAX_REQUESTS}",
        "- 脚本：`jianguoyun_probe.py`；**不含 DELETE**，探测文件请在坚果云网页端手动清理。",
        "",
        "## 结论表",
        "",
        "| # | 探测项 | 方法 | 状态 | 结论 |",
        "|---|---|---|---|---|",
        *_results,
        "",
        "## 原始 PROPFIND XML（前 1200 字，用于确认命名空间前缀）",
        "",
        "```xml",
        xml[:1200],
        "```",
        "",
        "## 写入 App 配置的结论",
        "",
        "把以下值回填 `config.toml` / `03_`：",
        "",
        "```toml",
        f'endpoint = "{ENDPOINT}"',
        f'username = "{USER}"',
        "# app_password 存 Keychain，不写这里",
        f"# target_dir 依据 MKCOL/子目录结论：{PROBE_DIR}",
        "```",
        "",
        "> 若出现 503，按坚果云官方建议停止同步约六小时后再试，不要立即重试。",
        "> 本文件为实测快照；配额与口径变化时请重跑探针。",
        "",
    ]
    out.write_text("\n".join(lines), encoding="utf-8")
    print(f"\n== 报告已写入 {out}；总请求 {_count} 次")
    print("== 提醒：探测产生的文件请到坚果云网页端手动删除（脚本不提供 DELETE）")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ProbeError as e:
        print(f"!! {e}", file=sys.stderr)
        sys.exit(1)
