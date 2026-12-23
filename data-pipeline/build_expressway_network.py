#!/usr/bin/env python3
"""產生 App 內建的 expressway_network.json（路線記錄判斷哪幾段走國道／快速道路／高架用）。

用法：
  python -I -X utf8 build_expressway_network.py --pbf taiwan-latest.osm.pbf

PBF 從 Geofabrik 下載全台檔案（https://download.geofabrik.de/asia/taiwan.html），約 330 MB；
只用標準函式庫解析，三趟掃描約 5 分鐘。快速道路很少變動，結果直接放進 repo，有新路段通車時再手動重跑。
資料來源與授權：© OpenStreetMap 貢獻者，ODbL。
"""
from __future__ import annotations

import argparse
import datetime as dt
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from speedcam_data import expressway_network as net  # noqa: E402

DEFAULT_OUTPUT = os.path.join(HERE, "..", "SpeedCam", "Resources", "expressway_network.json")
# 少於這個數量就當作資料有問題（2026-12 全台約 11,000 條）
MIN_EXPRESSWAY_WAYS = 8_000


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pbf", required=True, help="全台 .osm.pbf")
    parser.add_argument("--output", default=DEFAULT_OUTPUT)
    args = parser.parse_args(argv)

    started = time.time()
    x_ways, s_ways, coords, signals = net.extract(args.pbf)
    if len(x_ways) < MIN_EXPRESSWAY_WAYS:
        print(f"[錯誤] 快速道路只有 {len(x_ways)} 條，少於 {MIN_EXPRESSWAY_WAYS}，資料可能有問題，不寫入。")
        return 1
    data = net.build(x_ways, s_ways, coords, signals, dt.date.today().isoformat(), os.path.basename(args.pbf))
    with open(args.output, "w", encoding="utf-8", newline="\n") as f:
        f.write(net.dumps(data))
    print(f"道路 {len(data['ways'])} 段、切換點 {len(data['junctions'])} 個、紅綠燈 {len(data['signals']) // 2} 個；"
          f"已寫入 {os.path.normpath(args.output)}（{os.path.getsize(args.output) / 1024:.0f} KB，{time.time() - started:.0f} 秒）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
