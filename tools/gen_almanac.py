#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
gen_almanac.py —— 构建期用 MIT 库预生成 1901–2100 黄历静态 JSON

关键约束（对应 01_ / 02_ / 08_）：
  * 只用 **MIT** 的 6tail/lunar-python（或 tyme4ts）；**禁止使用 cnlunar / pyLunarCalendar（GPL-3.0）**。
  * 本脚本只在【构建期】运行，产物是静态 JSON + index/version 文件；
    App 运行时零 Python 依赖、零 GPL 代码，纯查表。
  * 宜忌属民俗数据、不同历书口径不一致；把数据版本写进 version.json 并在 UI 标注，
    当可替换资源，不当真理引擎。
  * 保留声明：「宜忌数据由 6tail Lunar（MIT）生成」必须出现在 THIRD_PARTY_LICENSES.md。

用法：
  pip install lunar_python            # MIT
  python3 gen_almanac.py              # 输出到 assets/almanac/
  python3 gen_almanac.py --single     # 额外产出合并的 almanac-all.json.gz
  python3 gen_almanac.py --check 100  # 抽 100 天做字段完整性检查（不写产物）

⚠️ 方法名需按 clone 后的 refs/lunar-python/README.md 校准：
  本脚本用 safe_get() 尝试多个常见方法名（getDayYi/getDayJi/getYearInGanZhi…），
  若某字段全为 None，请打开 refs/lunar-python/src/lunar_python/ 里的 LunarDay / LunarUtil
  核对实际 API 后补进别名列表，不要改成 GPL 库。
"""

import argparse
import gzip
import json
import random
import sys
from datetime import date, timedelta
from pathlib import Path

START, END = 1901, 2100
OUT_DIR = Path("assets/almanac")
SOURCE = "6tail/lunar-python"
LICENSE = "MIT"
DATA_VERSION = "lunar-python-1.4.9"   # 施工时按 pip show lunar_python 的实际版本写入（本机实测 1.4.9）

try:
    from lunar_python import Solar
except ImportError:
    print("!! 缺少依赖：pip install lunar_python  (MIT)", file=sys.stderr)
    print("   禁止改用 cnlunar / pyLunarCalendar（GPL-3.0，与闭源 dmg 冲突）", file=sys.stderr)
    sys.exit(2)


def safe_get(obj, names, default=None):
    """依次尝试多个方法名，兼容 6tail 各语言/版本 API 差异。"""
    if obj is None:
        return default
    for name in names:
        fn = getattr(obj, name, None)
        if callable(fn):
            try:
                val = fn()
                if val is not None:
                    return val
            except Exception:
                continue
        elif fn is not None:
            return fn
    return default


def as_list(v):
    if v is None:
        return []
    if isinstance(v, (list, tuple)):
        return [str(x) for x in v]
    return [str(v)]


def one_day(d: date):
    solar = Solar.fromYmd(d.year, d.month, d.day)
    lunar = solar.getLunar()

    # 宜 / 忌 —— 黄历卡的核心字段；不同版本可能挂在 Lunar 或 LunarDay 上
    yi = safe_get(lunar, ["getDayYi", "getDayYis", "getYi"], [])
    ji = safe_get(lunar, ["getDayJi", "getDayJis", "getJi"], [])

    return {
        "date": d.isoformat(),
        "lunar": safe_get(lunar, ["getMonthInChinese", "getDayInChinese"], ""),
        "lunar_ymd": "%s-%s" % (
            safe_get(lunar, ["getMonthInChinese"], ""),
            safe_get(lunar, ["getDayInChinese"], ""),
        ),
        "year_ganzhi": safe_get(lunar, ["getYearInGanZhi", "getYearGanZhi"], ""),
        "month_ganzhi": safe_get(lunar, ["getMonthInGanZhi", "getMonthGanZhi"], ""),
        "day_ganzhi": safe_get(lunar, ["getDayInGanZhi", "getDayGanZhi"], ""),
        "yi": as_list(yi),
        "ji": as_list(ji),
        "chong": safe_get(lunar, ["getDayChongDesc", "getChongDesc", "getChong"], ""),
        "sha": safe_get(lunar, ["getDaySha", "getSha"], ""),
        "jishen": as_list(safe_get(lunar, ["getDayJiShen", "getJiShen"], [])),
        "xiongsha": as_list(safe_get(lunar, ["getDayXiongSha", "getXiongSha"], [])),
        "jieqi": safe_get(lunar, ["getJieQi", "getCurrentJieQi"], ""),
        "festivals": as_list(safe_get(lunar, ["getFestivals", "getOtherFestivals"], [])),
    }


def shard_name(decade_start: int) -> str:
    return f"{decade_start}s.json"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--single", action="store_true", help="额外产出合并的 almanac-all.json.gz")
    ap.add_argument("--check", type=int, default=0, metavar="N", help="只抽 N 天做字段完整性检查")
    ap.add_argument("--out", type=str, default=str(OUT_DIR))
    args = ap.parse_args()
    out = Path(args.out)

    if args.check:
        missing = {}
        samples = []
        start = date(START, 1, 1)
        span = (date(END, 12, 31) - start).days
        for _ in range(args.check):
            d = start + timedelta(days=random.randint(0, span))
            rec = one_day(d)
            samples.append(rec)
            for k, v in rec.items():
                if v in (None, "", []):
                    missing[k] = missing.get(k, 0) + 1
        print(f"抽查 {args.check} 天，字段缺失统计：{json.dumps(missing, ensure_ascii=False)}")
        print("示例：", json.dumps(samples[0], ensure_ascii=False))
        print("若 yi/ji 全部缺失，请按 refs/lunar-python 的 LunarDay API 校准 safe_get 别名。")
        return 0

    out.mkdir(parents=True, exist_ok=True)
    shards = {}
    total_days = 0
    total_bytes = 0
    cur = date(START, 1, 1)
    last = date(END, 12, 31)
    shard_start = None
    shard = {}

    while cur <= last:
        decade = (cur.year // 10) * 10
        if shard_start is None:
            shard_start = decade
        if decade != shard_start:
            fn = shard_name(shard_start)
            payload = json.dumps(shard, ensure_ascii=False, separators=(",", ":"))
            (out / fn).write_text(payload, encoding="utf-8")
            shards[str(shard_start)] = fn
            total_bytes += len(payload.encode("utf-8"))
            shard = {}
            shard_start = decade
        shard[cur.isoformat()] = one_day(cur)
        total_days += 1
        cur += timedelta(days=1)

    if shard:
        fn = shard_name(shard_start)
        payload = json.dumps(shard, ensure_ascii=False, separators=(",", ":"))
        (out / fn).write_text(payload, encoding="utf-8")
        shards[str(shard_start)] = fn
        total_bytes += len(payload.encode("utf-8"))

    index = {
        "format_version": 1,
        "start": START,
        "end": END,
        "total_days": total_days,
        "shards": shards,
        "lookup": "按 date 的年份取 (year//10)*10 → shards[decade] → 该文件内以 YYYY-MM-DD 为 key 查表",
    }
    (out / "index.json").write_text(json.dumps(index, ensure_ascii=False, indent=2), encoding="utf-8")

    version = {
        "data_version": DATA_VERSION,
        "source": SOURCE,
        "source_url": "https://github.com/6tail/lunar-python",
        "license": LICENSE,
        "license_notice": "宜忌数据由 6tail Lunar（MIT）生成；请保留本声明于 THIRD_PARTY_LICENSES.md",
        "disclaimer": "宜忌属民俗数据，不同历书口径不一致，仅作参考；本资源可整体替换。",
        "fields": ["date", "lunar", "lunar_ymd", "year_ganzhi", "month_ganzhi", "day_ganzhi",
                   "yi", "ji", "chong", "sha", "jishen", "xiongsha", "jieqi", "festivals"],
        "generated_by": "tools/gen_almanac.py（构建期，运行期零依赖）",
        "gpl_excluded": True,
    }
    (out / "version.json").write_text(json.dumps(version, ensure_ascii=False, indent=2), encoding="utf-8")

    if args.single:
        merged = {}
        for fn in shards.values():
            merged.update(json.loads((out / fn).read_text(encoding="utf-8")))
        with gzip.open(out / "almanac-all.json.gz", "wt", encoding="utf-8") as f:
            json.dump(merged, f, ensure_ascii=False, separators=(",", ":"))
        print(f"合并 gzip：{(out / 'almanac-all.json.gz').stat().st_size / 1024 / 1024:.2f} MB")

    print(f"== 生成完成：{total_days} 天 / {len(shards)} 个分片 / 未压缩约 {total_bytes/1024/1024:.1f} MB")
    print(f"   输出目录：{out}")
    print("   下一步：按 09_ 的 M1 验收项，抽 100 天与只读区 GPL 库做交叉验证（只验证，不进产物）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
