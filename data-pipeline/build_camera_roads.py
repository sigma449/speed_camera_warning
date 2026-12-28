#!/usr/bin/env python3
"""產生 App 內建的照相點所在道路（SpeedCam/Resources/camera_roads.json）。

用法：
  python -I -X utf8 build_camera_roads.py --pbf taiwan-latest.osm.pbf --cameras 完整的cameras.json

PBF 從 Geofabrik 下載全台檔案（https://download.geofabrik.de/asia/taiwan.html），約 330 MB；cameras.json 用 CI 建置的完整版。
只用標準函式庫解析，兩趟掃描約 3 分鐘。沒重跑時，之後新增的照相點只是不在檔案裡，App 照常提醒，所以不用每週重跑。
資料來源與授權：© OpenStreetMap 貢獻者，ODbL。
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from speedcam_data import camera_roads, osm_pbf  # noqa: E402

# 少於這個數量就當作檔案不對（2026-12 全台約 22 萬條）
MIN_WAYS = 150_000


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--pbf", required=True, help="全台 .osm.pbf")
    parser.add_argument("--cameras", required=True, help="完整的 cameras.json")
    parser.add_argument("--output", default=os.path.join(HERE, "..", "SpeedCam", "Resources", "camera_roads.json"))
    args = parser.parse_args(argv)

    started = time.time()
    with open(args.cameras, encoding="utf-8") as f:
        cameras = json.load(f)["cameras"]

    ways: list[tuple[str, str, str, list[int]]] = []

    def on_way(_id: int, tags: dict, nodes: list[int]) -> None:
        if tags.get("highway") in camera_roads.ROAD_CLASSES:
            ways.append((tags["highway"], tags.get("name", ""), tags.get("ref", ""), nodes))

    osm_pbf.scan(args.pbf, on_way=on_way)
    if len(ways) < MIN_WAYS:
        print(f"[錯誤] 道路只有 {len(ways)} 條，少於 {MIN_WAYS}，檔案可能不完整，不寫入。")
        return 1
    coords = dict.fromkeys(node for way in ways for node in way[3])

    def on_node(node: int, lat: float, lon: float, _tags: dict) -> None:
        if node in coords:
            coords[node] = (lat, lon)

    osm_pbf.scan(args.pbf, on_node=on_node)
    usable = [(*way[:3], nodes) for way in ways if len(nodes := [n for n in way[3] if coords[n]]) >= 2]
    result = camera_roads.build(cameras, camera_roads.Roads(usable, coords, ((c["lat"], c["lon"]) for c in cameras)))
    data = {"generatedAt": dt.date.today().isoformat(), "attribution": camera_roads.ATTRIBUTION, **result}
    with open(args.output, "w", encoding="utf-8", newline="\n") as f:
        json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
        f.write("\n")
    print(f"找到所在道路 {len(result['roads'])}／{len(cameras)}，國道 {len(result['freeways'])}；"
          f"已寫入 {os.path.normpath(args.output)}（{time.time() - started:.0f} 秒）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
