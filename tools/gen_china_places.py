#!/usr/bin/env python3
"""生成中国省/市/区县索引（含中心点坐标），供天气地区搜索离线使用。

数据源：阿里云 DataV 行政区划 GeoJSON（areas_v3），properties 里带 adcode/name/level/center。
输出：assets/china-places.json
  [{"n":"城关区","p":"西藏自治区","c":"拉萨市","d":"城关区","x":91.1404,"y":29.6456,"l":"district"}, …]

为什么不用在线地理编码：Open-Meteo（GeoNames）对中文区县命中率低，
「西湖区」「都江堰市」这类常见地名经常搜不到；本地表可以做到精确到区县且断网可用。
"""

from __future__ import annotations

import json
import os
import time
import urllib.request

BASE = "https://geo.datav.aliyun.com/areas_v3/bound/{}.json"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "assets", "china-places.json")


def fetch(adcode: str) -> dict | None:
    url = BASE.format(adcode)
    for attempt in range(3):
        try:
            with urllib.request.urlopen(url, timeout=20) as r:
                if r.status != 200:
                    return None
                return json.loads(r.read().decode("utf-8"))
        except Exception:
            time.sleep(0.6 * (attempt + 1))
    return None


def center_of(props: dict) -> tuple[float, float] | None:
    c = props.get("center")
    if isinstance(c, list) and len(c) == 2:
        return float(c[1]), float(c[0])  # lat, lon
    return None


def main() -> None:
    out: list[dict] = []
    seen: set[tuple[str, str]] = set()

    top = fetch("100000_full")
    if not top:
        raise SystemExit("取不到全国省级数据")
    provinces = [f for f in top["features"] if f["properties"].get("adcode")]

    for pi, pf in enumerate(provinces):
        pp = pf["properties"]
        pname = pp.get("name", "")
        padcode = str(pp.get("adcode"))
        if center_of(pp):
            lat, lon = center_of(pp)
            out.append({"n": pname, "p": pname, "c": "", "d": "", "x": round(lon, 4), "y": round(lat, 4), "l": "province"})

        detail = fetch(f"{padcode}_full")
        if not detail:
            continue
        for cf in detail["features"]:
            cp = cf["properties"]
            cname = cp.get("name", "")
            if not cname or cname == pname:
                continue
            clevel = cp.get("level", "")
            cadcode = str(cp.get("adcode"))

            if clevel == "district":
                # 直辖市：省下面直接是区
                key = (cname, pname)
                if center_of(cp) and key not in seen:
                    seen.add(key)
                    lat, lon = center_of(cp)
                    out.append({"n": cname, "p": pname, "c": pname, "d": cname,
                                "x": round(lon, 4), "y": round(lat, 4), "l": "district"})
                continue

            if center_of(cp):
                lat, lon = center_of(cp)
                out.append({"n": cname, "p": pname, "c": cname, "d": "",
                            "x": round(lon, 4), "y": round(lat, 4), "l": "city"})

            # 取地级市下面的区县
            sub = fetch(f"{cadcode}_full")
            if not sub:
                continue
            for df in sub["features"]:
                dp = df["properties"]
                dname = dp.get("name", "")
                if not dname or dp.get("level") not in ("district", None):
                    continue
                key = (dname, cname, pname)
                if key in seen:
                    continue
                if not center_of(dp):
                    continue
                seen.add(key)
                lat, lon = center_of(dp)
                out.append({"n": dname, "p": pname, "c": cname, "d": dname,
                            "x": round(lon, 4), "y": round(lat, 4), "l": "district"})

        print(f"[{pi + 1}/{len(provinces)}] {pname} → 累计 {len(out)}", flush=True)
        time.sleep(0.12)

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print(f"写入 {OUT}，共 {len(out)} 条，{os.path.getsize(OUT) / 1024:.0f} KB")


if __name__ == "__main__":
    main()
